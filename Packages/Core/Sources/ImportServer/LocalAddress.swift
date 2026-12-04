// The device's address in the local network, from the interface list: IPv4 when it has a
// usable one, otherwise IPv6, so that the page can be reached on a network without IPv4.

import Darwin
import Foundation

/// An IPv4 or IPv6 address, kept as its bytes and shown in its canonical text form.
struct NetworkAddress: Hashable, Sendable {
    enum Family: Sendable {
        case ipv4
        case ipv6
    }

    /// The address in network byte order: 4 bytes for IPv4, 16 for IPv6.
    let bytes: [UInt8]
    /// The canonical text form, as inet_ntop writes it: dotted decimal for IPv4; for IPv6
    /// lower case with the longest run of zero groups compressed, without a zone.
    let text: String

    static let loopbackIPv4 = NetworkAddress("127.0.0.1")!
    static let loopbackIPv6 = NetworkAddress("::1")!

    var family: Family {
        bytes.count == 4 ? .ipv4 : .ipv6
    }

    /// The address as the host of a URL: plain for IPv4, in brackets for IPv6.
    var urlHost: String {
        family == .ipv4 ? text : "[\(text)]"
    }

    /// Reads an address in text form: dotted decimal for IPv4, or an IPv6 literal without
    /// brackets and without a zone. Nil for anything else. (Darwin's inet_pton takes a zone
    /// and writes it into the address's bytes, so a zone is refused before.)
    init?(_ text: String) {
        guard !text.contains("%") else { return nil }
        let family = text.contains(":") ? AF_INET6 : AF_INET
        var buffer = [UInt8](repeating: 0, count: family == AF_INET6 ? 16 : 4)
        guard inet_pton(family, text, &buffer) == 1 else { return nil }
        self.init(bytes: buffer)
    }

    /// An address from its 4 or 16 bytes in network byte order.
    init?(bytes: [UInt8]) {
        let family: Int32
        switch bytes.count {
        case 4: family = AF_INET
        case 16: family = AF_INET6
        default: return nil
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(family, bytes, &text, socklen_t(text.count)) != nil else { return nil }
        self.bytes = bytes
        self.text = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

enum LocalAddress {
    /// One address of one interface, as getifaddrs lists it.
    struct Interface: Equatable, Sendable {
        var name: String
        var address: NetworkAddress
        var flags: Int32
    }

    /// The address to show, read from the system's interface list. See `choose(from:)`.
    static func primaryAddress() -> NetworkAddress? {
        choose(from: interfaces())
    }

    /// The address to show. Only interfaces that are up and running count, and not loopback,
    /// point-to-point, tunnel or other virtual interfaces; among them Ethernet and Wi-Fi
    /// (en*) come first, by number.
    ///
    /// A usable IPv4 address wins: one that is not loopback, not link-local, not 0.0.0.0 and
    /// not in 192.0.0.0/24, the block reserved for protocol assignments, where the system's
    /// IPv4 translation on an IPv6-only network puts its own address. Without one, an IPv6
    /// address: a unique local address (fc00::/7) or a global unicast address (2000::/3).
    /// Link-local addresses are left out because browsers do not open them, and so is
    /// everything else (loopback, unspecified, multicast, IPv4-mapped and -compatible). The
    /// interface comes first, then a unique local address before a global one, then the
    /// order of the list. Whether a global address is temporary or deprecated is not known
    /// here: the flags that say so cannot be read with the tvOS SDK.
    static func choose(from interfaces: [Interface]) -> NetworkAddress? {
        let candidates = interfaces.enumerated().filter { isUsableInterface($0.element) }
        let ipv4 = candidates.filter { isUsableIPv4($0.element.address) }
        if !ipv4.isEmpty {
            return ipv4.min { order($0, $1, rank: { _ in 0 }) }?.element.address
        }
        let ipv6 = candidates.filter { ipv6Kind($0.element.address) != nil }
        return ipv6.min { order($0, $1, rank: { ipv6Kind($0.address) ?? .max }) }?.element.address
    }

    private static let virtualPrefixes = ["utun", "ipsec", "ppp", "gif", "stf", "awdl", "llw", "bridge", "anpi", "ap"]

    private static func isUsableInterface(_ interface: Interface) -> Bool {
        interface.flags & IFF_UP != 0 && interface.flags & IFF_RUNNING != 0
            && interface.flags & IFF_LOOPBACK == 0 && interface.flags & IFF_POINTOPOINT == 0
            && !virtualPrefixes.contains { interface.name.hasPrefix($0) }
    }

    private static func isUsableIPv4(_ address: NetworkAddress) -> Bool {
        guard address.family == .ipv4 else { return false }
        let bytes = address.bytes
        return bytes[0] != 127 && !(bytes[0] == 169 && bytes[1] == 254)
            && !(bytes[0] == 192 && bytes[1] == 0 && bytes[2] == 0) && bytes != [0, 0, 0, 0]
    }

    /// 0 for a unique local address, 1 for a global unicast address, nil for an IPv6
    /// address that is not shown and for IPv4.
    private static func ipv6Kind(_ address: NetworkAddress) -> Int? {
        guard address.family == .ipv6 else { return nil }
        if address.bytes[0] & 0xFE == 0xFC { return 0 }
        if address.bytes[0] & 0xE0 == 0x20 { return 1 }
        return nil
    }

    /// The interface's place: en* by number first, then every other interface, in the
    /// order of the list.
    private static func interfaceRank(_ name: String) -> (Int, Int) {
        guard name.hasPrefix("en") else { return (1, 0) }
        return (0, Int(name.dropFirst(2)) ?? .max)
    }

    /// Whether `a` comes before `b`: by interface, then by `rank`, then by place in the list.
    private static func order(_ a: (offset: Int, element: Interface), _ b: (offset: Int, element: Interface),
                              rank: (Interface) -> Int) -> Bool {
        let left = interfaceRank(a.element.name), right = interfaceRank(b.element.name)
        if left != right { return left < right }
        let leftRank = rank(a.element), rightRank = rank(b.element)
        if leftRank != rightRank { return leftRank < rightRank }
        return a.offset < b.offset
    }

    /// Every IPv4 and IPv6 address of every interface.
    static func interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [Interface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let socketAddress = entry.ifa_addr else { continue }
            let bytes: [UInt8]
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_INET:
                bytes = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
            case AF_INET6:
                bytes = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
            default:
                continue
            }
            guard let address = NetworkAddress(bytes: bytes) else { continue }
            result.append(Interface(name: String(cString: entry.ifa_name), address: address,
                                    flags: Int32(bitPattern: entry.ifa_flags)))
        }
        return result
    }
}
