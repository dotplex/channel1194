// ICMP and ICMPv6 echo packets with their IP headers, built and parsed by hand.

import Darwin

/// An IPv4 or IPv6 address as raw bytes.
struct IPAddress: Equatable, CustomStringConvertible, Sendable {
    let bytes: [UInt8]

    var isIPv6: Bool { bytes.count == 16 }

    init?(_ text: String) {
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            bytes = withUnsafeBytes(of: &v4) { Array($0) }
        } else if inet_pton(AF_INET6, text, &v6) == 1 {
            bytes = withUnsafeBytes(of: &v6) { Array($0) }
        } else {
            return nil
        }
    }

    init?(bytes: ArraySlice<UInt8>) {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        self.bytes = Array(bytes)
    }

    var description: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let family = isIPv6 ? AF_INET6 : AF_INET
        let result = bytes.withUnsafeBytes { raw in
            inet_ntop(family, raw.baseAddress, &buffer, socklen_t(buffer.count))
        }
        guard result != nil else { return "?" }
        let utf8 = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }
}

/// A parsed echo reply.
struct EchoReply: Equatable, Sendable {
    let source: IPAddress
    let identifier: UInt16
    let sequence: UInt16
}

enum ICMP {
    static let echoRequestIPv4: UInt8 = 8
    static let echoReplyIPv4: UInt8 = 0
    static let echoRequestIPv6: UInt8 = 128
    static let echoReplyIPv6: UInt8 = 129
    static let protocolICMP: UInt8 = 1
    static let protocolICMPv6: UInt8 = 58

    /// The Internet checksum (RFC 1071) over `bytes`, starting from a partial sum.
    static func checksum<C: Collection>(_ bytes: C, partialSum: UInt32 = 0) -> UInt16 where C.Element == UInt8 {
        var sum = partialSum
        var iterator = bytes.makeIterator()
        while let high = iterator.next() {
            let low = iterator.next() ?? 0
            sum += UInt32(high) << 8 | UInt32(low)
        }
        while sum > 0xFFFF {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum)
    }

    /// Sum of 16-bit words, not folded or inverted; for pseudo-headers.
    static func wordSum<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var sum: UInt32 = 0
        var iterator = bytes.makeIterator()
        while let high = iterator.next() {
            let low = iterator.next() ?? 0
            sum += UInt32(high) << 8 | UInt32(low)
        }
        return sum
    }

    /// An IPv4 or IPv6 packet carrying an echo request, with all checksums set.
    static func echoRequest(from source: IPAddress, to destination: IPAddress,
                            identifier: UInt16, sequence: UInt16, payload: [UInt8]) -> [UInt8] {
        precondition(source.isIPv6 == destination.isIPv6, "address families differ")
        var message: [UInt8] = [source.isIPv6 ? echoRequestIPv6 : echoRequestIPv4, 0, 0, 0]
        message += bigEndian(identifier) + bigEndian(sequence) + payload

        if source.isIPv6 {
            // The ICMPv6 checksum covers a pseudo-header (RFC 8200, section 8.1).
            let pseudo = source.bytes + destination.bytes
                + bigEndian(UInt32(message.count)) + [0, 0, 0, protocolICMPv6]
            let sum = checksum(message, partialSum: wordSum(pseudo))
            message[2] = UInt8(sum >> 8)
            message[3] = UInt8(sum & 0xFF)
            var header: [UInt8] = [0x60, 0, 0, 0]
            header += bigEndian(UInt16(message.count))
            header += [protocolICMPv6, 64]
            return header + source.bytes + destination.bytes + message
        }

        let sum = checksum(message)
        message[2] = UInt8(sum >> 8)
        message[3] = UInt8(sum & 0xFF)
        var header: [UInt8] = [0x45, 0]
        header += bigEndian(UInt16(20 + message.count))
        header += bigEndian(identifier) + [0, 0] // identification, no fragmentation
        header += [64, protocolICMP, 0, 0]        // TTL, protocol, checksum placeholder
        header += source.bytes + destination.bytes
        let headerSum = checksum(header)
        header[10] = UInt8(headerSum >> 8)
        header[11] = UInt8(headerSum & 0xFF)
        return header + message
    }

    /// Parses an IPv4 or IPv6 packet as an echo reply; nil if it is something else or
    /// a checksum is wrong.
    static func parseEchoReply(_ packet: [UInt8]) -> EchoReply? {
        guard let first = packet.first else { return nil }
        switch first >> 4 {
        case 4:
            let headerLength = Int(first & 0x0F) * 4
            guard headerLength >= 20, packet.count >= headerLength + 8,
                  packet[9] == protocolICMP,
                  checksum(packet[0..<headerLength]) == 0 else { return nil }
            let totalLength = Int(readUInt16(packet, 2))
            guard totalLength >= headerLength + 8, totalLength <= packet.count else { return nil }
            let message = packet[headerLength..<totalLength]
            guard message[message.startIndex] == echoReplyIPv4, checksum(message) == 0,
                  let source = IPAddress(bytes: packet[12..<16]) else { return nil }
            return EchoReply(source: source,
                             identifier: readUInt16(packet, headerLength + 4),
                             sequence: readUInt16(packet, headerLength + 6))
        case 6:
            guard packet.count >= 48, packet[6] == protocolICMPv6 else { return nil }
            let payloadLength = Int(readUInt16(packet, 4))
            guard payloadLength >= 8, 40 + payloadLength <= packet.count else { return nil }
            let message = packet[40..<(40 + payloadLength)]
            let pseudo = Array(packet[8..<40]) + bigEndian(UInt32(payloadLength)) + [0, 0, 0, protocolICMPv6]
            guard message[message.startIndex] == echoReplyIPv6,
                  checksum(message, partialSum: wordSum(pseudo)) == 0,
                  let source = IPAddress(bytes: packet[8..<24]) else { return nil }
            return EchoReply(source: source,
                             identifier: readUInt16(packet, 44),
                             sequence: readUInt16(packet, 46))
        default:
            return nil
        }
    }

    private static func bigEndian(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
}
