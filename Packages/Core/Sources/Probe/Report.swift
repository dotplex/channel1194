// Readable output of the bridge's values. Never prints profile content or secrets.

import Bridge
import Darwin
import Foundation

enum Report {
    static func evaluation(_ evaluation: ProfileEvaluation) -> String {
        var lines = ["Profile:"]
        lines.append("  remote: \(evaluation.remoteHost) port \(evaluation.remotePort) \(evaluation.remoteProtocol)")
        if !evaluation.friendlyName.isEmpty { lines.append("  name: \(evaluation.friendlyName)") }
        lines.append("  autologin: \(evaluation.isAutologin)")
        lines.append("  external PKI: \(evaluation.externalPKI)")
        lines.append("  private key password required: \(evaluation.privateKeyPasswordRequired)")
        if !evaluation.userLockedUsername.isEmpty { lines.append("  user-locked user name: yes") }
        if !evaluation.staticChallenge.isEmpty {
            lines.append("  static challenge: \(evaluation.staticChallenge) (echo: \(evaluation.staticChallengeEcho))")
        }
        if !evaluation.servers.isEmpty { lines.append("  selectable servers: \(evaluation.servers.count)") }
        return lines.joined(separator: "\n")
    }

    /// The line about the profile's client certificate, nil when the profile has none whose
    /// dates can be read: its validity in ISO 8601 (UTC), and whether it is expired or not
    /// yet valid at `now`. The probe still connects; servers do not say why they refuse a
    /// certificate.
    static func certificate(_ evaluation: ProfileEvaluation, now: Date = Date()) -> String? {
        certificate(notBefore: evaluation.certificateNotBefore, notAfter: evaluation.certificateNotAfter, now: now)
    }

    static func certificate(notBefore: Date?, notAfter: Date?, now: Date) -> String? {
        guard let notBefore, let notAfter else { return nil }
        var line = "client certificate: valid from \(notBefore.ISO8601Format()) to \(notAfter.ISO8601Format())"
        if now > notAfter {
            line += ", expired"
        } else if now < notBefore {
            line += ", not yet valid"
        }
        return line
    }

    /// The line about directives the core does not use and on which it ends a connect, nil
    /// without any: their names, never arguments. The probe still connects, to show the
    /// core's own failure.
    static func unusableDirectives(_ names: [String]) -> String? {
        names.isEmpty ? nil : "lines the core refuses: " + names.joined(separator: ", ")
    }

    static func settings(_ settings: TunnelSettings) -> String {
        var lines = ["Pushed configuration:"]
        if let remote = settings.remoteAddress {
            lines.append("  remote address: \(remote)\(settings.isRemoteAddressIPv6 ? " (IPv6)" : "")")
        }
        lines.append("  layer: \(settings.layer)")
        for address in settings.addresses {
            let gateway = address.gateway.map { " gateway \($0)" } ?? ""
            lines.append("  address: \(address.address)/\(address.prefixLength)\(gateway)\(address.isNet30 ? " net30" : "")")
        }
        lines.append("  redirect gateway: IPv4 \(settings.rerouteGatewayIPv4), IPv6 \(settings.rerouteGatewayIPv6), flags 0x\(String(settings.rerouteGatewayFlags.rawValue, radix: 16))")
        if settings.defaultRouteMetric >= 0 { lines.append("  default route metric: \(settings.defaultRouteMetric)") }
        for route in settings.includedRoutes { lines.append("  route: \(route.address)/\(route.prefixLength)\(metric(route))") }
        for route in settings.excludedRoutes { lines.append("  excluded route: \(route.address)/\(route.prefixLength)\(metric(route))") }
        if let dns = settings.dns {
            lines.append("  DNS\(dns.isFromDHCPOptions ? " (from dhcp-option)" : ""):")
            for server in dns.servers {
                let addresses = server.addresses.map { $0.port > 0 ? "\($0.address) port \($0.port)" : $0.address }
                var line = "    server \(server.priority): \(addresses.joined(separator: ", "))"
                if !server.resolveDomains.isEmpty { line += " for \(server.resolveDomains.joined(separator: ", "))" }
                if server.security != .unset { line += " DNSSEC \(name(server.security))" }
                if server.transport != .unset { line += " transport \(name(server.transport))" }
                if !server.serverName.isEmpty { line += " SNI \(server.serverName)" }
                lines.append(line)
            }
            if !dns.searchDomains.isEmpty { lines.append("    search domains: \(dns.searchDomains.joined(separator: ", "))") }
        } else {
            lines.append("  DNS: none")
        }
        lines.append("  MTU: \(settings.mtu > 0 ? String(settings.mtu) : "not set")")
        if !settings.sessionName.isEmpty { lines.append("  session name: \(settings.sessionName)") }
        lines.append("  allow IPv4: \(settings.allowIPv4), allow IPv6: \(settings.allowIPv6), allow local DNS: \(settings.allowLocalDNS)")
        if !settings.proxyBypassHosts.isEmpty { lines.append("  proxy bypass: \(settings.proxyBypassHosts.joined(separator: ", "))") }
        if let url = settings.proxyAutoConfigURL { lines.append("  proxy auto-config URL: \(url)") }
        if let proxy = settings.httpProxy { lines.append("  HTTP proxy: \(proxy.host) port \(proxy.port)") }
        if let proxy = settings.httpsProxy { lines.append("  HTTPS proxy: \(proxy.host) port \(proxy.port)") }
        if !settings.winsServers.isEmpty { lines.append("  WINS: \(settings.winsServers.joined(separator: ", "))") }
        return lines.joined(separator: "\n")
    }

    static func connection(_ info: ConnectionInfo) -> String {
        var lines = ["Connection:"]
        lines.append("  server: \(info.serverHost) port \(info.serverPort) \(info.serverProtocol), address \(info.serverAddress)")
        lines.append("  tunnel IPv4: \(dash(info.tunnelAddressIPv4)) gateway \(dash(info.gatewayIPv4))")
        lines.append("  tunnel IPv6: \(dash(info.tunnelAddressIPv6)) gateway \(dash(info.gatewayIPv6))")
        lines.append("  MTU: \(dash(info.mtu))")
        lines.append("  client address seen by the server: \(dash(info.clientAddress))")
        return lines.joined(separator: "\n")
    }

    static func statistics(_ stats: TransportStatistics) -> String {
        var lines = ["Transport statistics:"]
        lines.append("  in: \(stats.bytesIn) bytes, \(stats.packetsIn) packets")
        lines.append("  out: \(stats.bytesOut) bytes, \(stats.packetsOut) packets")
        lines.append("  last packet received: \(stats.millisecondsSinceLastPacketReceived >= 0 ? "\(stats.millisecondsSinceLastPacketReceived) ms ago" : "unknown")")
        lines.append("  dropped by the bridge: \(stats.droppedPacketsToCore) to the core, \(stats.droppedPacketsFromCore) from the core")
        return lines.joined(separator: "\n")
    }

    static func megabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    private static func metric(_ route: TunnelRoute) -> String {
        route.metric >= 0 ? " metric \(route.metric)" : ""
    }

    private static func dash(_ text: String) -> String {
        text.isEmpty ? "-" : text
    }

    private static func name(_ security: DNSSecurity) -> String {
        switch security {
        case .no: "no"
        case .yes: "yes"
        case .optional: "optional"
        default: "unset"
        }
    }

    private static func name(_ transport: DNSTransport) -> String {
        switch transport {
        case .plain: "plain"
        case .HTTPS: "HTTPS"
        case .TLS: "TLS"
        default: "unset"
        }
    }
}

/// The process's memory footprint (phys_footprint) now and at its peak.
func memoryFootprint() -> (current: UInt64, peak: UInt64)? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
}
