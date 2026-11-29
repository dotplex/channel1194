// Plays the phone or laptop in the import tests: reads the page from the app, encrypts a
// profile the way the page's script does, posts it and opens the answer. tvOS has no web
// view, so the encryption is CryptoKit's HPKE sender, in base mode with DHKEM(X25519,
// HKDF-SHA256), HKDF-SHA256 and ChaCha20-Poly1305 (RFC 9180).
//
// Upload body: version (1) | the app's public key (32) | encapsulated key (32) | ciphertext.
// The additional data is the version and the public key; HPKE's info is the label followed
// by the six-digit code. Message: version (1) | file name length (2) | file name | typed
// name length (2) | typed name | file length (4) | file, big-endian, names in UTF-8.
// Answer: {"sealed": base64(nonce (12) | ciphertext and tag)} under a key exported with the
// answer label, or {"error": reason} in the clear. An accepted profile that asks for
// anything brings a "signIn" object in its answer.
//
// The second upload, the sign-in details, goes to the same key with the same code, sealed
// the same way with version 2. Message: version (2) | for the user name, the password and the
// private key's password in turn: presence (1: 0 absent, 1 present) and, when present,
// length (2) and UTF-8 bytes | zeros up to the next multiple of 256 bytes.
//
// Requests go to 127.0.0.1 over a plain socket, one request per connection, as the app's
// server expects.

import CryptoKit
import Darwin
import Foundation

struct ImportSender {
    static let version: UInt8 = 1
    static let signInVersion: UInt8 = 2
    static let signInBlockLength = 256
    static let infoLabel = "profile-upload v1 code "
    static let answerLabel = "profile-upload v1 answer"

    let port: UInt16

    /// The port of an address shown on the screen, such as "http://127.0.0.1:8080".
    init?(address: String) {
        guard let port = URL(string: address)?.port, let value = UInt16(exactly: port) else { return nil }
        self.port = value
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    struct HTTPResult {
        var status: Int
        var body: Data
    }

    /// What an upload got back: the opened answer, or the reason in the clear.
    struct UploadResult {
        var status: Int
        /// The decrypted answer, such as ["result": "accepted"].
        var answer: [String: Any]?
        /// The reason of an upload that could not be opened, such as "wrong-code".
        var error: String?

        var result: String? { answer?["result"] as? String }
        var reason: String? { answer?["reason"] as? String }
        /// What an accepted profile asks for; nil when it asks for nothing.
        var signIn: SignInNeeds? { (answer?["signIn"] as? [String: Any]).map(SignInNeeds.init) }
    }

    /// The "signIn" object of an accepted profile's answer.
    struct SignInNeeds: Equatable {
        var userName: Bool
        var fixedUserName: String?
        var password: Bool
        var keyPassword: Bool
        var staticChallenge: Bool
        var savingAllowed: Bool

        init(userName: Bool = false, fixedUserName: String? = nil, password: Bool = false, keyPassword: Bool = false,
             staticChallenge: Bool = false, savingAllowed: Bool = true) {
            self.userName = userName
            self.fixedUserName = fixedUserName
            self.password = password
            self.keyPassword = keyPassword
            self.staticChallenge = staticChallenge
            self.savingAllowed = savingAllowed
        }

        init(_ object: [String: Any]) {
            self.init(userName: object["userName"] as? Bool ?? false,
                      fixedUserName: object["fixedUserName"] as? String,
                      password: object["password"] as? Bool ?? false,
                      keyPassword: object["keyPassword"] as? Bool ?? false,
                      staticChallenge: object["staticChallenge"] as? Bool ?? false,
                      savingAllowed: object["savingAllowed"] as? Bool ?? false)
        }

        /// The page shows its second step: for a user name the profile does not fix, or for
        /// a password of either kind that may be saved. The app applies the same rule.
        var asksOnPage: Bool {
            (userName && fixedUserName == nil) || (savingAllowed && (password || keyPassword))
        }
    }

    // MARK: - Page

    /// The public key in the page, as a browser would read it; nil while the app takes no
    /// upload.
    func fetchPublicKey() throws -> Data? {
        let response = try exchange(Data("GET / HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8))
        guard response.status == 200 else { throw Failure(description: "GET / answered \(response.status)") }
        let page = String(decoding: response.body, as: UTF8.self)
        guard let start = page.range(of: "data-key=\""),
              let end = page.range(of: "\"", range: start.upperBound..<page.endIndex) else {
            throw Failure(description: "The page has no key.")
        }
        let key = page[start.upperBound..<end.lowerBound]
        return key.isEmpty ? nil : Data(base64Encoded: String(key))
    }

    // MARK: - Upload

    /// Encrypts `file` to `publicKey` with `code`, posts it and opens the answer.
    func send(_ file: String, fileName: String = "profile.ovpn", typedName: String = "", code: String,
              publicKey: Data) throws -> UploadResult {
        let message = Self.message(file: Data(file.utf8), fileName: fileName, typedName: typedName)
        return try upload(message, version: Self.version, code: code, publicKey: publicKey)
    }

    /// Sends the sign-in details for the profile just accepted, sealed to the key and with
    /// the code of that profile's upload; nil values are left out, as the page leaves out
    /// empty fields.
    func sendSignIn(userName: String?, password: String?, keyPassword: String?, code: String,
                    publicKey: Data) throws -> UploadResult {
        let message = Self.signInMessage(userName: userName, password: password, keyPassword: keyPassword)
        return try upload(message, version: Self.signInVersion, code: code, publicKey: publicKey)
    }

    private func upload(_ message: Data, version: UInt8, code: String, publicKey: Data) throws -> UploadResult {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                     info: Data((Self.infoLabel + code).utf8))
        let header = Data([version]) + publicKey
        let ciphertext = try sender.seal(message, authenticating: header)
        let answerKey = try sender.exportSecret(context: Data(Self.answerLabel.utf8), outputByteCount: 32)
        let body = header + sender.encapsulatedKey + ciphertext

        let head = "POST /upload HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/octet-stream\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        let response = try exchange(Data(head.utf8) + body)
        let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
        var result = UploadResult(status: response.status, error: json["error"] as? String)
        if let sealed = (json["sealed"] as? String).flatMap({ Data(base64Encoded: $0) }) {
            let plaintext = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: answerKey)
            result.answer = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any]
        }
        return result
    }

    static func message(file: Data, fileName: String, typedName: String) -> Data {
        func length(_ value: Int, bytes: Int) -> Data {
            Data((0..<bytes).reversed().map { UInt8((value >> ($0 * 8)) & 0xFF) })
        }
        let name = Data(fileName.utf8)
        let typed = Data(typedName.utf8)
        return Data([version]) + length(name.count, bytes: 2) + name + length(typed.count, bytes: 2) + typed
            + length(file.count, bytes: 4) + file
    }

    static func signInMessage(userName: String?, password: String?, keyPassword: String?) -> Data {
        var message = Data([signInVersion])
        for value in [userName, password, keyPassword] {
            guard let value else {
                message.append(0)
                continue
            }
            let bytes = Data(value.utf8)
            message.append(contentsOf: [1, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)])
            message.append(bytes)
        }
        message.append(Data(count: (signInBlockLength - message.count % signInBlockLength) % signInBlockLength))
        return message
    }

    // MARK: - Socket

    private var host: String { "127.0.0.1:\(port)" }

    /// Whether anything accepts a connection on the port.
    func canConnect() -> Bool {
        guard let socket = try? connect() else { return false }
        close(socket)
        return true
    }

    /// Sends one request and reads the response until the server closes the connection.
    private func exchange(_ request: Data) throws -> HTTPResult {
        let socket = try connect()
        defer { close(socket) }
        try request.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let sent = Darwin.send(socket, buffer.baseAddress! + offset, buffer.count - offset, 0)
                guard sent > 0 else { throw Failure(description: "send failed: \(errno)") }
                offset += sent
            }
        }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = recv(socket, &chunk, chunk.count, 0)
            if count == 0 { break }
            guard count > 0 else { throw Failure(description: "recv failed: \(errno)") }
            data.append(contentsOf: chunk[0..<count])
        }
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else {
            throw Failure(description: "No complete response.")
        }
        let statusLine = String(decoding: data[..<end.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n").first ?? ""
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else {
            throw Failure(description: "Bad status line: \(statusLine)")
        }
        return HTTPResult(status: status, body: Data(data[end.upperBound...]))
    }

    private func connect() throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(description: "socket failed: \(errno)") }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(descriptor)
            throw Failure(description: "connect failed: \(code)")
        }
        return descriptor
    }
}

/// Synthetic profiles. The app's check accepts placeholder text in the certificate and key
/// blocks; nothing here is a real key.
enum TestProfiles {
    static func make(_ extra: [String] = [], certificate: Bool = true) -> String {
        var lines = ["client", "dev tun", "proto udp", "remote vpn.example.net 1194", "nobind",
                     "peer-fingerprint 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
                         + "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"]
        lines += extra
        if certificate {
            lines += ["<cert>", "placeholder-certificate-text", "</cert>", "<key>", "placeholder-key-text", "</key>"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static let good = make(["verb 3"])
    /// Refers to separate certificate and key files, which the app refuses.
    static let separateFiles = make(["ca ca.crt", "cert client.crt", "key client.key"], certificate: false)

    /// A certificate and a key block that the app takes as encrypted.
    static let encryptedKey = ["<cert>", "placeholder-certificate-text", "</cert>", "<key>",
                               "-----BEGIN ENCRYPTED PRIVATE KEY-----", "AAAA",
                               "-----END ENCRYPTED PRIVATE KEY-----", "</key>"]

    // One profile for each way of signing in that the import tells apart.
    static let userNameAndPassword = make(["auth-user-pass"])
    static let userNameAndPasswordWithoutCertificate = make(["auth-user-pass", "setenv CLIENT_CERT 0"],
                                                            certificate: false)
    static let staticChallenge = make(["auth-user-pass", "static-challenge \"Enter your PIN\" 1"])
    static let privateKeyPassword = make(encryptedKey, certificate: false)
}
