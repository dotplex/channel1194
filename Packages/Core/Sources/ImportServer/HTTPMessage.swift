// A minimal HTTP/1.1 request parser and response writer (RFC 9110, RFC 9112), for the few
// requests the import page makes. One request per connection: every response closes it.
// The parser has hard limits and treats anything it does not expect as an error.

import Foundation

struct HTTPRequest: Sendable {
    var method: String
    /// The request target as sent, in origin form ("/path?query").
    var target: String
    var headers: [(name: String, value: String)]
    var body: Data

    /// The target without its query, not percent-decoded.
    var path: String {
        String(target.prefix { $0 != "?" })
    }

    /// The value of the header `name` (case-insensitive), if it occurs.
    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

struct HTTPLimits: Sendable {
    /// Request line and header fields together, including their line ends.
    var maximumHeaderBytes = 8 * 1024
    var maximumHeaderCount = 64
    var maximumBodyBytes: Int
}

enum HTTPParseError: Error, Equatable {
    /// The first byte is that of a TLS record: a browser trying HTTPS.
    case tls
    case malformed
    case headersTooLarge
    case bodyTooLarge
    /// A body without Content-Length.
    case lengthRequired
    case transferEncodingNotSupported
    case versionNotSupported

    /// The status of the response sent before closing, or nil to close without one.
    var status: Int? {
        switch self {
        case .tls: nil
        case .malformed: 400
        case .headersTooLarge: 431
        case .bodyTooLarge: 413
        case .lengthRequired: 411
        case .transferEncodingNotSupported: 501
        case .versionNotSupported: 505
        }
    }
}

/// Collects the bytes of one request. Feed it what arrives; it returns the request once the
/// header section and the whole body are in, and throws as soon as the input is invalid.
struct HTTPRequestParser {
    let limits: HTTPLimits
    private var buffer: [UInt8] = []
    private var head: (method: String, target: String, headers: [(name: String, value: String)])?
    private var bodyStart = 0
    private var bodyLength = 0
    /// Where the search for the end of the header section resumes.
    private var scanned = 0

    init(limits: HTTPLimits) {
        self.limits = limits
    }

    mutating func feed(_ data: Data) throws(HTTPParseError) -> HTTPRequest? {
        if buffer.isEmpty, let first = data.first {
            if first == 0x16 { throw .tls }
            // A request line starts with a method, which is a token of upper-case letters here.
            guard (0x41...0x5A).contains(first) else { throw .malformed }
        }
        buffer.append(contentsOf: data)
        if head == nil {
            guard let end = try headerEnd() else {
                if buffer.count > limits.maximumHeaderBytes { throw .headersTooLarge }
                return nil
            }
            guard end <= limits.maximumHeaderBytes else { throw .headersTooLarge }
            try parseHead(buffer[0..<end - 4])
            bodyStart = end
        }
        guard let head, buffer.count - bodyStart >= bodyLength else { return nil }
        // Bytes after the body (a pipelined request) are ignored: the connection closes.
        let body = Data(buffer[bodyStart..<bodyStart + bodyLength])
        return HTTPRequest(method: head.method, target: head.target, headers: head.headers, body: body)
    }

    /// The index just after the CR LF CR LF that ends the header section. A bare LF or a NUL
    /// is refused as soon as it arrives, so that such input does not wait for the deadline.
    private mutating func headerEnd() throws(HTTPParseError) -> Int? {
        let limit = min(buffer.count, limits.maximumHeaderBytes + 4)
        var index = scanned
        defer { scanned = index }
        while index < limit {
            let byte = buffer[index]
            if byte == 0 { throw .malformed }
            if byte == 10 {
                guard index > 0, buffer[index - 1] == 13 else { throw .malformed }
                if index >= 3, buffer[index - 2] == 10, buffer[index - 3] == 13 { return index + 1 }
            }
            index += 1
        }
        return nil
    }

    private mutating func parseHead(_ bytes: ArraySlice<UInt8>) throws(HTTPParseError) {
        var lines: [ArraySlice<UInt8>] = []
        var lineStart = bytes.startIndex
        var index = bytes.startIndex
        while index < bytes.endIndex {
            if bytes[index] == 13 {
                guard index + 1 < bytes.endIndex, bytes[index + 1] == 10 else { throw .malformed }
                lines.append(bytes[lineStart..<index])
                index += 2
                lineStart = index
                continue
            }
            // A bare LF or a NUL anywhere in the header section is refused.
            if bytes[index] == 10 || bytes[index] == 0 { throw .malformed }
            index += 1
        }
        lines.append(bytes[lineStart..<bytes.endIndex])
        guard let requestLine = lines.first else { throw .malformed }
        let (method, target) = try Self.parseRequestLine(requestLine)

        let fieldLines = lines.dropFirst()
        guard fieldLines.count <= limits.maximumHeaderCount else { throw .headersTooLarge }
        var headers: [(name: String, value: String)] = []
        for line in fieldLines {
            headers.append(try Self.parseField(line))
        }

        if headers.contains(where: { $0.name.caseInsensitiveCompare("Transfer-Encoding") == .orderedSame }) {
            throw .transferEncodingNotSupported
        }
        let lengths = headers.filter { $0.name.caseInsensitiveCompare("Content-Length") == .orderedSame }.map(\.value)
        if let first = lengths.first {
            guard lengths.allSatisfy({ $0 == first }), !first.isEmpty, first.count <= 12,
                  first.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let length = Int(first) else {
                throw .malformed
            }
            guard length <= limits.maximumBodyBytes else { throw .bodyTooLarge }
            bodyLength = length
        } else if method == "POST" || method == "PUT" || method == "PATCH" {
            throw .lengthRequired
        }
        head = (method, target, headers)
    }

    private static func parseRequestLine(_ line: ArraySlice<UInt8>) throws(HTTPParseError) -> (String, String) {
        let parts = line.split(separator: 0x20, omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw .malformed }
        let method = parts[0], target = parts[1], version = parts[2]
        guard !method.isEmpty, method.count <= 16, method.allSatisfy({ (0x41...0x5A).contains($0) }) else {
            throw .malformed
        }
        // Origin form only, visible ASCII.
        guard target.first == 0x2F, target.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw .malformed }
        guard version.count == 8, version.starts(with: Array("HTTP/".utf8)) else { throw .malformed }
        guard version.elementsEqual(Array("HTTP/1.1".utf8)) || version.elementsEqual(Array("HTTP/1.0".utf8)) else {
            throw .versionNotSupported
        }
        return (String(decoding: method, as: UTF8.self), String(decoding: target, as: UTF8.self))
    }

    private static func parseField(_ line: ArraySlice<UInt8>) throws(HTTPParseError) -> (name: String, value: String) {
        guard let colon = line.firstIndex(of: 0x3A), colon > line.startIndex else { throw .malformed }
        let name = line[line.startIndex..<colon]
        // A token; this also refuses obsolete line folding and white space before the colon.
        guard name.allSatisfy(isTokenCharacter) else { throw .malformed }
        var value = line[(colon + 1)...]
        while let first = value.first, first == 0x20 || first == 0x09 { value = value.dropFirst() }
        while let last = value.last, last == 0x20 || last == 0x09 { value = value.dropLast() }
        guard value.allSatisfy({ $0 == 0x09 || $0 >= 0x20 && $0 != 0x7F }) else { throw .malformed }
        return (String(decoding: name, as: UTF8.self), String(decoding: value, as: UTF8.self))
    }

    private static func isTokenCharacter(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        case UInt8(ascii: "!"), UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "%"), UInt8(ascii: "&"),
             UInt8(ascii: "'"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."),
             UInt8(ascii: "^"), UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "|"), UInt8(ascii: "~"): true
        default: false
        }
    }
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(name: String, value: String)]
    var body: Data

    init(status: Int, headers: [(name: String, value: String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// A response without a body, for requests refused before they reach the site.
    static func bare(status: Int) -> HTTPResponse {
        HTTPResponse(status: status, headers: [
            ("Cache-Control", "no-store"),
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
            ("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'"),
        ])
    }

    /// The status line, the headers with Content-Length and Connection: close, and the body.
    func serialized(includeBody: Bool = true) -> Data {
        var text = "HTTP/1.1 \(status) \(Self.reasonPhrase(status))\r\n"
        for (name, value) in headers {
            text += "\(name): \(value)\r\n"
        }
        text += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(text.utf8)
        if includeBody { data.append(body) }
        return data
    }

    static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 410: "Gone"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 421: "Misdirected Request"
        case 431: "Request Header Fields Too Large"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        case 505: "HTTP Version Not Supported"
        default: "Status"
        }
    }
}
