// Maps the pushed configuration to NetworkExtension's packet tunnel settings. A pure
// function of TunnelNetworkConfiguration, so that tests can build any input.

import Bridge
import Darwin
import Foundation
import NetworkExtension
import Shared

/// Address families whose traffic is routed into the tunnel only to be dropped.
public struct BlockedFamilies: Equatable, Sendable {
    public var ipv4 = false
    public var ipv6 = false

    public init(ipv4: Bool = false, ipv6: Bool = false) {
        self.ipv4 = ipv4
        self.ipv6 = ipv6
    }

    public var isEmpty: Bool { !ipv4 && !ipv6 }
}

/// The settings to apply, with what the mapping left out or changed.
public struct MappedNetworkSettings {
    public let settings: NEPacketTunnelNetworkSettings
    /// Log lines about parts of the configuration that were ignored or adjusted.
    public let notes: [String]
    /// Families whose packets the engine must drop instead of handing them to the core.
    public let blockedFamilies: BlockedFamilies
}

public enum NetworkSettingsMapper {
    /// Used when the core reported no server address; NetworkExtension needs one.
    public static let fallbackRemoteAddress = "127.0.0.1"
    /// Placeholder interface addresses for a family that is blocked and has no address of
    /// its own: the IPv4 dummy address (RFC 7600) and an address of the IPv6 discard-only
    /// prefix (RFC 6666).
    public static let placeholderIPv4Address = "192.0.0.8"
    public static let placeholderIPv6Address = "100::1"

    public static func map(_ configuration: TunnelNetworkConfiguration) -> Result<MappedNetworkSettings, TunnelFailure> {
        var notes: [String] = []

        guard configuration.layer == 3 else {
            return .failure(TunnelFailure(.unsupportedServerConfiguration, detail: "layer \(configuration.layer) tunnel (dev tap)"))
        }

        var remote = configuration.remoteAddress ?? ""
        if remote.isEmpty {
            remote = fallbackRemoteAddress
            notes.append("No server address reported; using \(fallbackRemoteAddress) as the tunnel's remote address")
        }
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remote)

        let v4Addresses = configuration.addresses.filter { !$0.isIPv6 }
        let v6Addresses = configuration.addresses.filter { $0.isIPv6 }
        for address in v4Addresses where !isValid(address.address, ipv6: false) || !(0...32).contains(address.prefixLength) {
            return .failure(TunnelFailure(.unsupportedServerConfiguration, detail: "invalid IPv4 address \(address.address)/\(address.prefixLength)"))
        }
        for address in v6Addresses where !isValid(address.address, ipv6: true) || !(0...128).contains(address.prefixLength) {
            return .failure(TunnelFailure(.unsupportedServerConfiguration, detail: "invalid IPv6 address \(address.address)/\(address.prefixLength)"))
        }
        if v4Addresses.isEmpty && v6Addresses.isEmpty {
            return .failure(TunnelFailure(.unsupportedServerConfiguration, detail: "no tunnel address"))
        }

        // A family is blocked when the profile says so (block-ipv4, block-ipv6) and has no
        // address; the core's comment says an address overrides the block. A redirected
        // family without an address is blocked too, so that its traffic cannot leak past
        // the tunnel the server asked for.
        var blocked = BlockedFamilies()
        blocked.ipv4 = v4Addresses.isEmpty && (!configuration.allowIPv4 || configuration.rerouteGatewayIPv4)
        blocked.ipv6 = v6Addresses.isEmpty && (!configuration.allowIPv6 || configuration.rerouteGatewayIPv6)

        let v4Routes = configuration.includedRoutes.filter { !$0.isIPv6 }
        let v6Routes = configuration.includedRoutes.filter { $0.isIPv6 }
        let v4Excluded = configuration.excludedRoutes.filter { !$0.isIPv6 }
        let v6Excluded = configuration.excludedRoutes.filter { $0.isIPv6 }

        if !v4Addresses.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: v4Addresses.map(\.address),
                                      subnetMasks: v4Addresses.map { subnetMask(prefixLength: $0.prefixLength) })
            if configuration.rerouteGatewayIPv4 {
                ipv4.includedRoutes = [NEIPv4Route.default()]
            } else {
                let routes = v4Routes.compactMap { ipv4Route($0, notes: &notes) }
                if !routes.isEmpty { ipv4.includedRoutes = routes }
            }
            let excluded = v4Excluded.compactMap { ipv4Route($0, notes: &notes) }
            if !excluded.isEmpty { ipv4.excludedRoutes = excluded }
            settings.ipv4Settings = ipv4
        } else if blocked.ipv4 {
            let ipv4 = NEIPv4Settings(addresses: [placeholderIPv4Address], subnetMasks: ["255.255.255.255"])
            ipv4.includedRoutes = [NEIPv4Route.default()]
            settings.ipv4Settings = ipv4
            notes.append("IPv4 is blocked: no IPv4 tunnel address, IPv4 traffic is dropped")
        } else if !v4Routes.isEmpty {
            notes.append("IPv4 routes ignored: no IPv4 tunnel address")
        }

        if !v6Addresses.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: v6Addresses.map(\.address),
                                      networkPrefixLengths: v6Addresses.map { NSNumber(value: $0.prefixLength) })
            if configuration.rerouteGatewayIPv6 {
                ipv6.includedRoutes = [NEIPv6Route.default()]
            } else {
                let routes = v6Routes.compactMap { ipv6Route($0, notes: &notes) }
                if !routes.isEmpty { ipv6.includedRoutes = routes }
            }
            let excluded = v6Excluded.compactMap { ipv6Route($0, notes: &notes) }
            if !excluded.isEmpty { ipv6.excludedRoutes = excluded }
            settings.ipv6Settings = ipv6
        } else if blocked.ipv6 {
            let ipv6 = NEIPv6Settings(addresses: [placeholderIPv6Address], networkPrefixLengths: [128])
            ipv6.includedRoutes = [NEIPv6Route.default()]
            settings.ipv6Settings = ipv6
            notes.append("IPv6 is blocked: no IPv6 tunnel address, IPv6 traffic is dropped")
        } else if !v6Routes.isEmpty {
            notes.append("IPv6 routes ignored: no IPv6 tunnel address")
        }

        if configuration.rerouteGatewayFlags & RedirectGatewayFlags.blockLocal.rawValue != 0 {
            // tvOS offers no setting to keep local networks out of the tunnel's reach.
            notes.append("redirect-gateway block-local is not supported and ignored")
        }

        if let dns = configuration.dns {
            settings.dnsSettings = dnsSettings(dns, redirected: configuration.rerouteGatewayIPv4 || configuration.rerouteGatewayIPv6,
                                               notes: &notes)
        }

        if configuration.mtu > 0 {
            settings.mtu = NSNumber(value: configuration.mtu)
        }

        settings.proxySettings = proxySettings(configuration, notes: &notes)

        if !configuration.winsServers.isEmpty {
            notes.append("WINS servers ignored")
        }

        return .success(MappedNetworkSettings(settings: settings, notes: notes, blockedFamilies: blocked))
    }

    // MARK: DNS

    /// NEDNSSettings holds one server list and one protocol for all match domains. The
    /// highest-priority server decides the protocol; servers of another protocol are left
    /// out. DNS over HTTPS is left out because the core gives no URL path for it.
    static func dnsSettings(_ dns: TunnelNetworkConfiguration.DNS, redirected: Bool, notes: inout [String]) -> NEDNSSettings? {
        var servers = dns.servers.enumerated()
            .sorted { ($0.element.priority, $0.offset) < ($1.element.priority, $1.offset) }
            .map(\.element)
        if servers.contains(where: { $0.transport == .https }) {
            notes.append("DNS over HTTPS servers ignored")
            servers.removeAll { $0.transport == .https }
        }
        guard let first = servers.first else {
            if !dns.servers.isEmpty || !dns.searchDomains.isEmpty { notes.append("No usable DNS server; DNS settings ignored") }
            return nil
        }

        let useTLS = first.transport == .tls
        let chosen = servers.filter {
            useTLS ? ($0.transport == .tls && $0.serverName == first.serverName) : ($0.transport != .tls)
        }
        if chosen.count < servers.count {
            notes.append("DNS servers of another protocol than the first ignored")
        }

        var addresses: [String] = []
        let defaultPort = useTLS ? 853 : 53
        for server in chosen {
            for address in server.addresses {
                guard isValid(address.address, ipv6: false) || isValid(address.address, ipv6: true) else {
                    notes.append("Invalid DNS server address \(address.address) ignored")
                    continue
                }
                guard address.port == 0 || address.port == defaultPort else {
                    notes.append("DNS server \(address.address) on port \(address.port) ignored: only port \(defaultPort) is supported")
                    continue
                }
                if !addresses.contains(address.address) { addresses.append(address.address) }
            }
        }
        guard !addresses.isEmpty else {
            notes.append("No usable DNS server; DNS settings ignored")
            return nil
        }

        let settings: NEDNSSettings
        if useTLS {
            let tls = NEDNSOverTLSSettings(servers: addresses)
            tls.serverName = first.serverName.isEmpty ? nil : first.serverName
            settings = tls
        } else {
            settings = NEDNSSettings(servers: addresses)
        }
        if !dns.searchDomains.isEmpty { settings.searchDomains = dns.searchDomains }

        // All DNS goes through the tunnel when the gateway is redirected or a server
        // resolves everything; otherwise only the servers' resolve domains (split DNS).
        if redirected || chosen.contains(where: { $0.resolveDomains.isEmpty }) {
            settings.matchDomains = [""]
        } else {
            var domains: [String] = []
            for domain in chosen.flatMap(\.resolveDomains) where !domains.contains(domain) {
                domains.append(domain)
            }
            settings.matchDomains = domains
        }
        return settings
    }

    // MARK: Proxy

    static func proxySettings(_ configuration: TunnelNetworkConfiguration, notes: inout [String]) -> NEProxySettings? {
        var used = false
        let proxy = NEProxySettings()
        if let http = configuration.httpProxy, !http.host.isEmpty, (1...65535).contains(http.port) {
            proxy.httpEnabled = true
            proxy.httpServer = NEProxyServer(address: http.host, port: http.port)
            used = true
        }
        if let https = configuration.httpsProxy, !https.host.isEmpty, (1...65535).contains(https.port) {
            proxy.httpsEnabled = true
            proxy.httpsServer = NEProxyServer(address: https.host, port: https.port)
            used = true
        }
        if let text = configuration.proxyAutoConfigURL, !text.isEmpty {
            if let url = URL(string: text), url.scheme != nil {
                proxy.autoProxyConfigurationEnabled = true
                proxy.proxyAutoConfigurationURL = url
                used = true
            } else {
                notes.append("Invalid proxy auto-configuration URL ignored")
            }
        }
        guard used else { return nil }
        if !configuration.proxyBypassHosts.isEmpty { proxy.exceptionList = configuration.proxyBypassHosts }
        return proxy
    }

    // MARK: Helpers

    static func ipv4Route(_ route: TunnelNetworkConfiguration.Route, notes: inout [String]) -> NEIPv4Route? {
        guard isValid(route.address, ipv6: false), (0...32).contains(route.prefixLength) else {
            notes.append("Invalid IPv4 route \(route.address)/\(route.prefixLength) ignored")
            return nil
        }
        return NEIPv4Route(destinationAddress: route.address, subnetMask: subnetMask(prefixLength: route.prefixLength))
    }

    static func ipv6Route(_ route: TunnelNetworkConfiguration.Route, notes: inout [String]) -> NEIPv6Route? {
        guard isValid(route.address, ipv6: true), (0...128).contains(route.prefixLength) else {
            notes.append("Invalid IPv6 route \(route.address)/\(route.prefixLength) ignored")
            return nil
        }
        return NEIPv6Route(destinationAddress: route.address, networkPrefixLength: NSNumber(value: route.prefixLength))
    }

    /// The dotted IPv4 mask for a prefix length of 0 to 32.
    static func subnetMask(prefixLength: Int) -> String {
        let length = min(max(prefixLength, 0), 32)
        let mask: UInt32 = length == 0 ? 0 : ~UInt32(0) << (32 - length)
        return [24, 16, 8, 0].map { String((mask >> $0) & 0xFF) }.joined(separator: ".")
    }

    static func isValid(_ address: String, ipv6: Bool) -> Bool {
        if ipv6 {
            var storage = in6_addr()
            return inet_pton(AF_INET6, address, &storage) == 1
        } else {
            var storage = in_addr()
            return inet_pton(AF_INET, address, &storage) == 1
        }
    }
}
