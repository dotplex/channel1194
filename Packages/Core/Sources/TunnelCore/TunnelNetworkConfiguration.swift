// The configuration the server pushed, as a plain Swift value. Bridge's TunnelSettings
// cannot be constructed from Swift, so the engine converts it into this value first and
// the mapping to NetworkExtension works on this value only.

import Bridge
import Foundation

public struct TunnelNetworkConfiguration: Equatable, Sendable {
    public struct Address: Equatable, Sendable {
        public var address: String
        public var prefixLength: Int
        public var gateway: String?
        public var isIPv6: Bool
        public var isNet30: Bool

        public init(address: String, prefixLength: Int, gateway: String? = nil, isIPv6: Bool, isNet30: Bool = false) {
            self.address = address
            self.prefixLength = prefixLength
            self.gateway = gateway
            self.isIPv6 = isIPv6
            self.isNet30 = isNet30
        }
    }

    public struct Route: Equatable, Sendable {
        public var address: String
        public var prefixLength: Int
        /// -1 when not set.
        public var metric: Int
        public var isIPv6: Bool

        public init(address: String, prefixLength: Int, metric: Int = -1, isIPv6: Bool) {
            self.address = address
            self.prefixLength = prefixLength
            self.metric = metric
            self.isIPv6 = isIPv6
        }
    }

    public enum DNSSecurity: Equatable, Sendable {
        case unset, no, yes, optional
    }

    public enum DNSTransport: Equatable, Sendable {
        case unset, plain, https, tls
    }

    public struct DNSServerAddress: Equatable, Sendable {
        public var address: String
        /// 0 for the default port.
        public var port: Int

        public init(address: String, port: Int = 0) {
            self.address = address
            self.port = port
        }
    }

    public struct DNSServer: Equatable, Sendable {
        public var priority: Int
        public var addresses: [DNSServerAddress]
        /// Domains this server resolves; empty means all.
        public var resolveDomains: [String]
        public var security: DNSSecurity
        public var transport: DNSTransport
        /// Server name for DNS over TLS or HTTPS; may be empty.
        public var serverName: String

        public init(priority: Int = 0, addresses: [DNSServerAddress], resolveDomains: [String] = [],
                    security: DNSSecurity = .unset, transport: DNSTransport = .unset, serverName: String = "") {
            self.priority = priority
            self.addresses = addresses
            self.resolveDomains = resolveDomains
            self.security = security
            self.transport = transport
            self.serverName = serverName
        }
    }

    public struct DNS: Equatable, Sendable {
        /// Ordered by priority.
        public var servers: [DNSServer]
        public var searchDomains: [String]
        public var fromDHCPOptions: Bool

        public init(servers: [DNSServer], searchDomains: [String] = [], fromDHCPOptions: Bool = false) {
            self.servers = servers
            self.searchDomains = searchDomains
            self.fromDHCPOptions = fromDHCPOptions
        }
    }

    public struct ProxyServer: Equatable, Sendable {
        public var host: String
        public var port: Int

        public init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    public var remoteAddress: String?
    public var remoteAddressIsIPv6: Bool = false
    /// 3 (IP) or 2 (Ethernet).
    public var layer: Int = 3
    public var addresses: [Address] = []
    /// -1 when not set.
    public var defaultRouteMetric: Int = -1
    public var rerouteGatewayIPv4: Bool = false
    public var rerouteGatewayIPv6: Bool = false
    /// The core's redirect-gateway flags (RedirectGatewayFlags).
    public var rerouteGatewayFlags: UInt32 = 0
    public var includedRoutes: [Route] = []
    public var excludedRoutes: [Route] = []
    public var dns: DNS?
    /// 0 when not set.
    public var mtu: Int = 0
    public var sessionName: String = ""
    public var allowIPv4: Bool = true
    public var allowIPv6: Bool = true
    public var allowLocalDNS: Bool = true
    public var proxyBypassHosts: [String] = []
    public var proxyAutoConfigURL: String?
    public var httpProxy: ProxyServer?
    public var httpsProxy: ProxyServer?
    public var winsServers: [String] = []

    public init() {}
}

// MARK: - From Bridge

extension TunnelNetworkConfiguration {
    /// Copies every field of Bridge's settings.
    public init(_ settings: TunnelSettings) {
        remoteAddress = settings.remoteAddress
        remoteAddressIsIPv6 = settings.isRemoteAddressIPv6
        layer = settings.layer
        addresses = settings.addresses.map {
            Address(address: $0.address, prefixLength: $0.prefixLength, gateway: $0.gateway,
                    isIPv6: $0.isIPv6, isNet30: $0.isNet30)
        }
        defaultRouteMetric = settings.defaultRouteMetric
        rerouteGatewayIPv4 = settings.rerouteGatewayIPv4
        rerouteGatewayIPv6 = settings.rerouteGatewayIPv6
        rerouteGatewayFlags = settings.rerouteGatewayFlags.rawValue
        includedRoutes = settings.includedRoutes.map(Route.init)
        excludedRoutes = settings.excludedRoutes.map(Route.init)
        dns = settings.dns.map(DNS.init)
        mtu = settings.mtu
        sessionName = settings.sessionName
        allowIPv4 = settings.allowIPv4
        allowIPv6 = settings.allowIPv6
        allowLocalDNS = settings.allowLocalDNS
        proxyBypassHosts = settings.proxyBypassHosts
        proxyAutoConfigURL = settings.proxyAutoConfigURL
        httpProxy = settings.httpProxy.map { ProxyServer(host: $0.host, port: $0.port) }
        httpsProxy = settings.httpsProxy.map { ProxyServer(host: $0.host, port: $0.port) }
        winsServers = settings.winsServers
    }
}

extension TunnelNetworkConfiguration.Route {
    init(_ route: TunnelRoute) {
        self.init(address: route.address, prefixLength: route.prefixLength, metric: route.metric, isIPv6: route.isIPv6)
    }
}

extension TunnelNetworkConfiguration.DNS {
    init(_ dns: DNSSettings) {
        self.init(servers: dns.servers.map(TunnelNetworkConfiguration.DNSServer.init),
                  searchDomains: dns.searchDomains,
                  fromDHCPOptions: dns.isFromDHCPOptions)
    }
}

extension TunnelNetworkConfiguration.DNSServer {
    init(_ server: Bridge.DNSServer) {
        let security: TunnelNetworkConfiguration.DNSSecurity
        switch server.security {
        case .no: security = .no
        case .yes: security = .yes
        case .optional: security = .optional
        default: security = .unset
        }
        let transport: TunnelNetworkConfiguration.DNSTransport
        switch server.transport {
        case .plain: transport = .plain
        case .HTTPS: transport = .https
        case .TLS: transport = .tls
        default: transport = .unset
        }
        self.init(priority: server.priority,
                  addresses: server.addresses.map { .init(address: $0.address, port: $0.port) },
                  resolveDomains: server.resolveDomains,
                  security: security,
                  transport: transport,
                  serverName: server.serverName)
    }
}
