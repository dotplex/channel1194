import AppCore
import CryptoKit
import Darwin
import Foundation
import TestMaterial
import XCTest

@testable import ImportServer

/// Waits until `condition` holds, checking every few milliseconds, and fails after `timeout`.
@MainActor
func waitUntil(_ description: String, timeout: Duration = .seconds(10),
               file: StaticString = #filePath, line: UInt = #line,
               _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline {
            XCTFail("Timed out waiting until \(description)", file: file, line: line)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Synthetic profiles. The core's reading accepts placeholder text in the certificate and
/// key blocks; nothing here is a real key.
enum Profiles {
    static let fingerprint = "peer-fingerprint 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
        + "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"

    static func make(remote: String? = "remote vpn.example.net 1194", _ extra: [String] = [],
                     certificate: Bool = true) -> String {
        var lines = ["client", "dev tun", "proto udp"]
        if let remote { lines.append(remote) }
        lines += ["nobind", fingerprint]
        lines += extra
        if certificate {
            lines += ["<cert>", "placeholder-certificate-text", "</cert>", "<key>", "placeholder-key-text", "</key>"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static let good = make(["verb 3", "setenv UNIQUE_MARKER marker-7f3a9c"])

    /// A certificate and a key block that the core takes as encrypted.
    static let encryptedKey = ["<cert>", "placeholder-certificate-text", "</cert>", "<key>",
                               "-----BEGIN ENCRYPTED PRIVATE KEY-----", "AAAA",
                               "-----END ENCRYPTED PRIVATE KEY-----", "</key>"]

    // Profiles that sign in with more than the certificate, one for each kind the page tells
    // apart. The marker line makes each profile's text distinct.
    static let userNameAndPassword = make(["auth-user-pass", "setenv UNIQUE_MARKER marker-51c0"])
    static let passwordSaveNotAllowed = make(["auth-user-pass", "setenv ALLOW_PASSWORD_SAVE 0"])
    static let fixedUserName = make(["setenv USERNAME alice", "auth-user-pass"])
    static let privateKeyPassword = make(encryptedKey, certificate: false)
    static let userNameAndPasswordAndKey = make(["auth-user-pass"] + encryptedKey, certificate: false)
    static let staticChallenge = make(["auth-user-pass", "static-challenge \"Enter your PIN\" 1"])
    /// Fixed user name, no saving, a static challenge: nothing to type on the page.
    static let fixedUserNameChallengeNoSave = make(["setenv USERNAME alice", "auth-user-pass",
                                                     "setenv ALLOW_PASSWORD_SAVE 0", "static-challenge \"PIN\" 1"])
    static let privateKeyPasswordNoSave = make(encryptedKey + ["setenv ALLOW_PASSWORD_SAVE 0"], certificate: false)
    static let fixedUserNameKeyChallengeNoSave = make(["setenv USERNAME alice", "auth-user-pass",
                                                        "setenv ALLOW_PASSWORD_SAVE 0", "static-challenge \"PIN\" 1"]
                                                       + encryptedKey, certificate: false)

    /// One profile for each reason the check refuses a file, with the reason code the page gets.
    static let refused: [(name: String, data: Data, reason: String)] = [
        ("not text", Data([0xC3, 0x28, 0x41]), "not-text"),
        ("empty", Data(" \n".utf8), "empty"),
        ("files", Data(make(["ca ca.crt", "cert client.crt", "key client.key"], certificate: false).utf8), "refers-to-files"),
        ("external", Data(make(certificate: false).utf8), "needs-external-certificate"),
        ("unreadable", Data("client\nremote vpn.example.net 1194\n<ca>\nunterminated\n".utf8), "unreadable"),
        ("too large", Data(repeating: UInt8(ascii: "#"), count: ProfileCheck.maximumSize + 1), "too-large"),
        ("expired", Data(make(["<cert>", TestCertificates.expired, "</cert>", "<key>", "placeholder-key-text", "</key>"],
                              certificate: false).utf8), "certificate-expired"),
        ("unusable", Data(unusableDirectives.utf8), "unusable-directives"),
    ]

    /// With a real certificate and key, which the core's check of unused directives needs.
    static let unusableDirectives = TestKeyMaterial.profile(key: TestKeyMaterial.plainKey,
                                                            extra: "topology subnet\nverify-hash AB:CD\nlog vpn.log\n")
    static let unusableDirective = TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: "ping 10\nno-iv\n")
}

/// The sending side in Swift, on CryptoKit, used only in tests.
enum TestSender {
    static func seal(publicKey: Data, code: String, message: UploadMessage) throws -> (body: Data, answerKey: SymmetricKey) {
        try seal(publicKey: publicKey, code: code, version: UploadProtocol.version, plaintext: message.encoded())
    }

    static func seal(publicKey: Data, code: String, credentials: CredentialsMessage) throws
        -> (body: Data, answerKey: SymmetricKey) {
        try seal(publicKey: publicKey, code: code, version: UploadProtocol.credentialsVersion,
                 plaintext: credentials.encoded())
    }

    static func seal(publicKey: Data, code: String, version: UInt8, plaintext: Data) throws
        -> (body: Data, answerKey: SymmetricKey) {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: UploadProtocol.ciphersuite,
                                     info: UploadProtocol.info(code: code))
        let header = Data([version]) + publicKey
        let ciphertext = try sender.seal(plaintext, authenticating: header)
        let answerKey = try sender.exportSecret(context: Data(UploadProtocol.answerLabel.utf8), outputByteCount: 32)
        return (header + sender.encapsulatedKey + ciphertext, answerKey)
    }

    static func openAnswer(_ sealed: Data, key: SymmetricKey) throws -> [String: Any] {
        let plaintext = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: key)
        return try JSONSerialization.jsonObject(with: plaintext) as? [String: Any] ?? [:]
    }
}

/// A parsed HTTP response as the tests see it.
struct RawResponse {
    var status: Int
    var headers: [String: String]
    var body: Data

    init?(_ data: Data) {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, statusLine[0] == "HTTP/1.1", let status = Int(statusLine[1]) else { return nil }
        self.status = status
        headers = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        body = Data(data[end.upperBound...])
    }

    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
}

/// A blocking TCP client on 127.0.0.1, or on ::1 with `ipv6`, for raw bytes. Use it off the
/// main actor.
final class RawSocket: @unchecked Sendable {
    let descriptor: Int32

    init?(port: UInt16, timeout: TimeInterval = 5, ipv6: Bool = false) {
        descriptor = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var time = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        let result: Int32
        if ipv6 {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard result == 0 else {
            close(descriptor)
            return nil
        }
    }

    deinit {
        close(descriptor)
    }

    /// Sends all of `data`; false if the server closed or reset the connection.
    @discardableResult
    func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let sent = Darwin.send(descriptor, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if sent <= 0 { return false }
                offset += sent
            }
            return true
        }
    }

    enum End: Equatable {
        /// The server closed the connection (or reset it).
        case closed
        /// Nothing more arrived within the timeout; the connection is still open.
        case timedOut
    }

    /// Reads until the server closes or the timeout passes.
    func receiveAll() -> (data: Data, end: End) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = recv(descriptor, &buffer, buffer.count, 0)
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return (data, .closed)
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return (data, .timedOut)
            } else {
                return (data, .closed)
            }
        }
    }

    /// Connects, sends `request`, and reads the whole answer.
    static func exchange(port: UInt16, _ request: Data, timeout: TimeInterval = 5,
                         ipv6: Bool = false) async -> (data: Data, end: End)? {
        await Task.detached {
            guard let socket = RawSocket(port: port, timeout: timeout, ipv6: ipv6) else { return nil }
            socket.send(request)
            return socket.receiveAll()
        }.value
    }
}

/// Builds request bytes.
func rawRequest(_ method: String = "GET", _ target: String = "/", host: String,
                headers: [String] = [], body: Data = Data()) -> Data {
    var text = "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\n"
    for header in headers { text += header + "\r\n" }
    if !body.isEmpty || method == "POST" { text += "Content-Length: \(body.count)\r\n" }
    text += "\r\n"
    return Data(text.utf8) + body
}

/// Records every byte the server receives and sends.
final class ByteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var received = Data()
    private var sent = Data()

    var tap: HTTPServer.Tap {
        { [self] direction, data in
            lock.lock()
            defer { lock.unlock() }
            switch direction {
            case .received: received.append(data)
            case .sent: sent.append(data)
            }
        }
    }

    var all: (received: Data, sent: Data) {
        lock.lock()
        defer { lock.unlock() }
        return (received, sent)
    }
}

struct NotStarted: Error {}

extension NetworkAddress {
    /// An address the test spells out; fails the test if it does not parse.
    static func of(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> NetworkAddress {
        guard let address = NetworkAddress(text) else {
            XCTFail("not an address: \(text)", file: file, line: line)
            return .loopbackIPv4
        }
        return address
    }
}

/// A clock that moves only when told, for the pause after failed attempts.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { instant } }

    func advance(by duration: Duration) {
        lock.withLock { instant += duration }
    }
}

/// A fixed code for the tests that search raw bytes for it: random digits could occur in
/// them by chance.
let secretTestCode = "917253"

/// A session on 127.0.0.1, or on ::1 with `ipv6`, with a port the system picks, started and
/// waiting.
@MainActor
func startedSession(appName: String = "Example App", deviceName: String = "Living Room",
                    timeout: Duration = .seconds(20), maximumConnections: Int = 8,
                    tap: HTTPServer.Tap? = nil, code: String? = nil, clock: TestClock? = nil, ipv6: Bool = false,
                    file: StaticString = #filePath, line: UInt = #line) async throws -> (ImportSession, UInt16) {
    var options = ImportSession.Options()
    options.address = { ipv6 ? .loopbackIPv6 : .loopbackIPv4 }
    options.server.preferredPorts = []
    options.server.loopbackOnly = ipv6 ? .ipv6 : .ipv4
    options.server.connectionTimeout = timeout
    options.server.maximumConnections = maximumConnections
    options.tap = tap
    if let code { options.code = { code } }
    if let clock { options.now = { clock.now } }
    let session = ImportSession(appName: appName, deviceName: deviceName, options: options)
    session.start()
    await waitUntil("the session waits", file: file, line: line) {
        if case .waiting = session.state { return true }
        if case .failed = session.state { return true }
        return false
    }
    guard let invitation = session.invitation, let port = URLComponents(string: invitation.address)?.port else {
        XCTFail("session did not start: \(session.state)", file: file, line: line)
        throw NotStarted()
    }
    return (session, UInt16(port))
}

extension ImportSession {
    var invitation: Invitation? {
        if case .waiting(let invitation) = state { return invitation }
        return nil
    }

    var candidate: ProfileCandidate? {
        if case .received(let candidate) = state { return candidate }
        return nil
    }

    /// The public key the page would get now, read from the page itself.
    func currentPublicKey() -> Data? {
        let hosts = allowedHosts
        let host = hosts.addresses.first.map { "\($0.urlHost):\(hosts.port)" } ?? ""
        let response = respond(to: HTTPRequest(method: "GET", target: "/", headers: [("Host", host)], body: Data()))
        let html = String(decoding: response.body, as: UTF8.self)
        guard let range = html.range(of: "data-key=\""),
              let end = html.range(of: "\"", range: range.upperBound..<html.endIndex) else { return nil }
        let key = Data(base64Encoded: String(html[range.upperBound..<end.lowerBound]))
        return key?.isEmpty == false ? key : nil
    }
}
