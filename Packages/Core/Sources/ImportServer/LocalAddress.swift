// The device's primary IPv4 address in the local network, from the interface list.

import Darwin
import Foundation

enum LocalAddress {
    struct Interface: Equatable, Sendable {
        var name: String
        var address: String
        var flags: Int32
    }

    /// The address to show: up and running, not loopback, not point-to-point, not a tunnel
    /// or other virtual interface, not link-local; Ethernet and Wi-Fi (en*) first.
    static func primaryIPv4() -> String? {
        choose(from: interfaces())
    }

    static func choose(from interfaces: [Interface]) -> String? {
        let virtualPrefixes = ["utun", "ipsec", "ppp", "gif", "stf", "awdl", "llw", "bridge", "anpi", "ap"]
        let usable = interfaces.filter { interface in
            interface.flags & IFF_UP != 0 && interface.flags & IFF_RUNNING != 0
                && interface.flags & IFF_LOOPBACK == 0 && interface.flags & IFF_POINTOPOINT == 0
                && !virtualPrefixes.contains { interface.name.hasPrefix($0) }
                && !interface.address.hasPrefix("169.254.") && !interface.address.hasPrefix("127.")
                && interface.address != "0.0.0.0"
        }
        let preferred = usable.filter { $0.name.hasPrefix("en") }
            .sorted { (Int($0.name.dropFirst(2)) ?? .max) < (Int($1.name.dropFirst(2)) ?? .max) }
        return (preferred.first ?? usable.first)?.address
    }

    static func interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [Interface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let length = host.firstIndex(of: 0) ?? host.count
            result.append(Interface(name: String(cString: entry.ifa_name),
                                    address: String(decoding: host[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self),
                                    flags: Int32(bitPattern: entry.ifa_flags)))
        }
        return result
    }
}
