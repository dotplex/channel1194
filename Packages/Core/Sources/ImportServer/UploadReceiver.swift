// The receiving side of the encrypted upload: HPKE (RFC 9180) in base mode with
// DHKEM(X25519, HKDF-SHA256), HKDF-SHA256 and ChaCha20-Poly1305, through CryptoKit. The
// page's script (Page/hpke.js) is the sending side; the two must agree on everything in
// UploadProtocol, on both messages and on the answer.
//
// There are two kinds of upload, both sealed the same way to the round's key with the
// round's code in `info`: the profile, and after it the sign-in details the user typed on
// the page. The first byte of the body names the kind, is part of the additional data and
// is repeated as the first byte of the message, so that one kind can never be opened as
// the other.

import AppCore
import CryptoKit
import Foundation
import Shared

/// The constants both sides share.
enum UploadProtocol {
    /// The first byte of a profile upload and of its message.
    static let version: UInt8 = 1
    /// The first byte of a sign-in upload and of its message.
    static let credentialsVersion: UInt8 = 2
    static let ciphersuite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    /// Followed by the six-digit code, this is HPKE's `info`. The code is never sent.
    static let infoLabel = "profile-upload v1 code "
    /// The exporter context of the key for the answer.
    static let answerLabel = "profile-upload v1 answer"
    static let codeLength = 6
    /// Failed decryptions after which the key pair and the code are replaced.
    static let maximumFailedAttempts = 5
    static let keyLength = 32
    static let tagLength = 16
    static let maximumNameBytes = 1024
    /// Version, recipient public key, encapsulated key.
    static let headerLength = 1 + keyLength + keyLength
    /// The longest message: version, two names with their lengths, the file with its length.
    static let maximumMessageLength = 1 + 2 + maximumNameBytes + 2 + maximumNameBytes + 4 + ProfileCheck.maximumSize
    /// The longest upload body.
    static let maximumBodyLength = headerLength + maximumMessageLength + tagLength
    /// The most characters (Unicode scalars) in a user name or password: the core's own
    /// limit for a user name, and for a password when it checks strictly.
    static let maximumCredentialCharacters = 512
    /// The most UTF-8 bytes in one sign-in value: the longest value of the allowed length.
    static let maximumCredentialBytes = 4 * maximumCredentialCharacters
    /// A sign-in message is padded with zeros to a multiple of this, so that its length
    /// tells nothing about the length of the values.
    static let credentialsBlockLength = 256

    static func info(code: String) -> Data {
        Data((infoLabel + code).utf8)
    }
}

/// What the page encrypts: the file, the name it had and the name the user typed.
struct UploadMessage: Equatable, Sendable {
    var file: Data
    var fileName: String
    var typedName: String

    struct Malformed: Error {}

    /// version (1) | file name length (2) | file name | typed name length (2) | typed name |
    /// file length (4) | file. Lengths big-endian, names UTF-8, nothing after the file.
    func encoded() -> Data {
        var out = Data([UploadProtocol.version])
        let name = Data(fileName.utf8.prefix(UploadProtocol.maximumNameBytes))
        let typed = Data(typedName.utf8.prefix(UploadProtocol.maximumNameBytes))
        out.append(contentsOf: [UInt8(name.count >> 8), UInt8(name.count & 0xFF)])
        out.append(name)
        out.append(contentsOf: [UInt8(typed.count >> 8), UInt8(typed.count & 0xFF)])
        out.append(typed)
        let length = UInt32(file.count)
        out.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF),
                                UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        out.append(file)
        return out
    }

    static func decode(_ data: Data) throws(Malformed) -> UploadMessage {
        var reader = ByteReader(data)
        guard try reader.byte() == UploadProtocol.version else { throw Malformed() }
        let fileName = try reader.string(length: Int(try reader.uint16()))
        let typedName = try reader.string(length: Int(try reader.uint16()))
        let file = try reader.bytes(Int(try reader.uint32()))
        guard reader.isAtEnd else { throw Malformed() }
        return UploadMessage(file: file, fileName: fileName, typedName: typedName)
    }
}

/// What the page encrypts in its second step: the sign-in details the user typed. Each
/// value is present or absent; an absent value is not the same as an empty one.
struct CredentialsMessage: Equatable, Sendable {
    var userName: String?
    var password: String?
    var privateKeyPassword: String?

    /// version (1) | for the user name, the password and the password of the private key in
    /// turn: presence (1: 0 absent, 1 present) and, when present, length (2) and UTF-8 bytes |
    /// zeros up to the next multiple of `credentialsBlockLength` bytes in all (fewer than one
    /// block). Lengths big-endian.
    /// Values are written as they are; `isAcceptable` decides whether they can be used.
    func encoded() -> Data {
        var out = Data([UploadProtocol.credentialsVersion])
        for value in [userName, password, privateKeyPassword] {
            guard let value else {
                out.append(0)
                continue
            }
            let bytes = Data(value.utf8.prefix(0xFFFF))
            out.append(contentsOf: [1, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)])
            out.append(bytes)
        }
        let block = UploadProtocol.credentialsBlockLength
        out.append(Data(count: (block - out.count % block) % block))
        return out
    }

    static func decode(_ data: Data) throws(UploadMessage.Malformed) -> CredentialsMessage {
        var reader = ByteReader(data)
        guard try reader.byte() == UploadProtocol.credentialsVersion else { throw UploadMessage.Malformed() }
        var values: [String?] = []
        for _ in 0..<3 {
            switch try reader.byte() {
            case 0:
                values.append(nil)
            case 1:
                let length = Int(try reader.uint16())
                guard length <= UploadProtocol.maximumCredentialBytes else { throw UploadMessage.Malformed() }
                values.append(try reader.string(length: length, maximum: UploadProtocol.maximumCredentialBytes))
            default:
                throw UploadMessage.Malformed()
            }
        }
        // The padding: zeros, fewer than one block, up to a multiple of the block length.
        let padding = data.endIndex - reader.offset
        guard padding < UploadProtocol.credentialsBlockLength, data.count % UploadProtocol.credentialsBlockLength == 0,
              try reader.bytes(padding).allSatisfy({ $0 == 0 }) else {
            throw UploadMessage.Malformed()
        }
        return CredentialsMessage(userName: values[0], password: values[1], privateKeyPassword: values[2])
    }

    /// Every present value is at most `maximumCredentialCharacters` long and holds no control
    /// character.
    var isAcceptable: Bool {
        [userName, password, privateKeyPassword].allSatisfy { value in
            guard let value else { return true }
            return value.unicodeScalars.count <= UploadProtocol.maximumCredentialCharacters
                && !value.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
    }

    /// The values that `requirements` asks for and that may be kept on the device: the user
    /// name when one is asked and the profile does not fix it, the passwords when they are
    /// asked and the profile allows saving them. Nil when nothing is left.
    func credentials(for requirements: SignInRequirements) -> StoredCredentials? {
        let save = requirements.allowsPasswordSave
        let credentials = StoredCredentials(
            userName: requirements.userNameAndPassword && requirements.lockedUserName == nil ? userName : nil,
            password: requirements.userNameAndPassword && save ? password : nil,
            privateKeyPassword: requirements.privateKeyPassword && save ? privateKeyPassword : nil)
        return credentials == StoredCredentials() ? nil : credentials
    }
}

extension CredentialsMessage: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        func presence(_ value: String?) -> String { value == nil ? "none" : "set" }
        return "CredentialsMessage(userName: \(presence(userName)), password: \(presence(password)), "
            + "privateKeyPassword: \(presence(privateKeyPassword)))"
    }

    var debugDescription: String { description }

    /// No children, so that dump() and the debugger show the description only.
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Reads big-endian fields from the front of a buffer; any overrun is `Malformed`.
private struct ByteReader {
    private let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var isAtEnd: Bool { offset == data.endIndex }

    mutating func bytes(_ count: Int) throws(UploadMessage.Malformed) -> Data {
        guard count >= 0, data.endIndex - offset >= count else { throw UploadMessage.Malformed() }
        defer { offset += count }
        return data.subdata(in: offset..<offset + count)
    }

    mutating func byte() throws(UploadMessage.Malformed) -> UInt8 {
        try bytes(1)[0]
    }

    mutating func uint16() throws(UploadMessage.Malformed) -> UInt16 {
        let raw = try bytes(2)
        return UInt16(raw[raw.startIndex]) << 8 | UInt16(raw[raw.startIndex + 1])
    }

    mutating func uint32() throws(UploadMessage.Malformed) -> UInt32 {
        let raw = try bytes(4)
        return raw.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    mutating func string(length: Int, maximum: Int = UploadProtocol.maximumNameBytes)
        throws(UploadMessage.Malformed) -> String {
        guard length <= maximum,
              let text = String(data: try bytes(length), encoding: .utf8) else { throw UploadMessage.Malformed() }
        return text
    }
}

/// One round's key pair and code, and the count of failed decryptions. In memory only.
struct UploadReceiver: Sendable {
    let privateKey: Curve25519.KeyAgreement.PrivateKey
    let code: String
    private(set) var failedAttempts = 0

    enum OpenFailure: Error, Equatable {
        /// Not an upload of this protocol version, or cut short.
        case malformed
        /// Encrypted to another key pair: the page was loaded before the code changed.
        case staleKey
        /// Does not decrypt with this key pair and code: most likely a wrong code.
        case decryption
    }

    struct Opened {
        var message: UploadMessage
        /// The key for the answer, exported from the same HPKE context.
        var answerKey: SymmetricKey
    }

    struct OpenedCredentials {
        var message: CredentialsMessage
        /// The key for the answer, exported from the same HPKE context.
        var answerKey: SymmetricKey
    }

    /// The kind of upload a body claims to be by its first byte; nil for neither.
    static func kind(of body: Data) -> UploadKind? {
        body.first.flatMap(UploadKind.init(rawValue:))
    }

    /// Whether `body` is long enough and sealed to this key pair, whatever its kind.
    func isSealedToThisKey(_ body: Data) -> Bool {
        let start = body.startIndex
        guard body.count >= UploadProtocol.headerLength + UploadProtocol.tagLength else { return false }
        return body[start + 1..<start + 1 + UploadProtocol.keyLength].elementsEqual(publicKey)
    }

    init(privateKey: Curve25519.KeyAgreement.PrivateKey = .init(), code: String = UploadReceiver.randomCode()) {
        self.privateKey = privateKey
        self.code = code
    }

    var publicKey: Data { privateKey.publicKey.rawRepresentation }

    /// Whether the key pair and the code must be replaced.
    var isExhausted: Bool { failedAttempts >= UploadProtocol.maximumFailedAttempts }

    /// Six decimal digits, uniformly random, leading zeros allowed.
    static func randomCode() -> String {
        var generator = SystemRandomNumberGenerator()
        let value = UInt32.random(in: 0..<1_000_000, using: &generator)
        let digits = String(value)
        return String(repeating: "0", count: UploadProtocol.codeLength - digits.count) + digits
    }

    /// Opens a profile upload. A body that does not decrypt counts as a failed attempt; a
    /// malformed body or one for an earlier key pair does not.
    mutating func open(_ body: Data) -> Result<Opened, OpenFailure> {
        openSealed(body, version: UploadProtocol.version).flatMap { plaintext, answerKey in
            guard let message = try? UploadMessage.decode(plaintext) else { return .failure(.malformed) }
            return .success(Opened(message: message, answerKey: answerKey))
        }
    }

    /// Opens a sign-in upload, counting failures as `open` does.
    mutating func openCredentials(_ body: Data) -> Result<OpenedCredentials, OpenFailure> {
        openSealed(body, version: UploadProtocol.credentialsVersion).flatMap { plaintext, answerKey in
            guard let message = try? CredentialsMessage.decode(plaintext) else { return .failure(.malformed) }
            return .success(OpenedCredentials(message: message, answerKey: answerKey))
        }
    }

    /// The plaintext of a body that starts with `version`, and the key for the answer.
    private mutating func openSealed(_ body: Data, version: UInt8) -> Result<(Data, SymmetricKey), OpenFailure> {
        let start = body.startIndex
        let header = UploadProtocol.headerLength
        guard body.count >= header + UploadProtocol.tagLength, body[start] == version else {
            return .failure(.malformed)
        }
        let additionalData = body.subdata(in: start..<start + 1 + UploadProtocol.keyLength)
        guard additionalData.dropFirst().elementsEqual(publicKey) else { return .failure(.staleKey) }
        let encapsulatedKey = body.subdata(in: start + 1 + UploadProtocol.keyLength..<start + header)
        let ciphertext = body.subdata(in: start + header..<body.endIndex)
        do {
            var recipient = try HPKE.Recipient(privateKey: privateKey, ciphersuite: UploadProtocol.ciphersuite,
                                               info: UploadProtocol.info(code: code),
                                               encapsulatedKey: encapsulatedKey)
            let plaintext = try recipient.open(ciphertext, authenticating: additionalData)
            let answerKey = try recipient.exportSecret(context: Data(UploadProtocol.answerLabel.utf8),
                                                       outputByteCount: 32)
            return .success((plaintext, answerKey))
        } catch {
            failedAttempts += 1
            return .failure(.decryption)
        }
    }

    /// nonce (12) | ciphertext | tag (16), ChaCha20-Poly1305 with a random nonce.
    static func sealAnswer(_ answer: Data, with key: SymmetricKey) throws -> Data {
        try ChaChaPoly.seal(answer, using: key).combined
    }
}

/// The two kinds of upload, by the first byte of the body and of the message.
enum UploadKind: UInt8, Sendable {
    case profile = 1
    case credentials = 2
}

/// What the page is told after an upload that decrypted.
enum UploadAnswer: Equatable, Sendable {
    /// Sign-in details taken.
    case accepted
    /// A profile accepted, with what it needs to sign in.
    case acceptedProfile(SignInRequirements)
    case refused(ProfileRefusal)
    /// Sign-in details that are too long or hold control characters; the page may send
    /// others.
    case refusedCredentials

    /// The plaintext of the sealed answer: {"result": "accepted"}, for a profile with
    /// "signIn" when it asks for anything (see `signInObject`); or {"result": "refused",
    /// "reason": code, ...}, with "files" for separate files, "message" for an unreadable
    /// profile, "directives" (names only) for directives the core cannot use and "expiry"
    /// (ISO 8601, UTC) for an expired certificate, and the reason
    /// "invalid-sign-in" for sign-in details that cannot be used.
    func json() -> Data {
        var object: [String: Any] = [:]
        switch self {
        case .accepted:
            object["result"] = "accepted"
        case .acceptedProfile(let requirements):
            object["result"] = "accepted"
            if requirements.asksForAnything { object["signIn"] = Self.signInObject(requirements) }
        case .refusedCredentials:
            object["result"] = "refused"
            object["reason"] = "invalid-sign-in"
        case .refused(let refusal):
            object["result"] = "refused"
            object["reason"] = Self.reasonCode(refusal)
            switch refusal {
            case .refersToFiles(let files): object["files"] = files
            case .unreadable(let message): object["message"] = message
            case .tooLarge(let limit): object["limit"] = limit
            case .certificateExpired(let expiry): object["expiry"] = expiry.ISO8601Format()
            case .unusableDirectives(let names): object["directives"] = names
            default: break
            }
        }
        // Only strings, numbers, booleans, arrays of strings and one level of objects:
        // serialisation cannot fail.
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// What the page needs to know for its second step, and nothing else of the profile:
    /// "userName" (a user name and password are asked), "fixedUserName" (only when the
    /// profile fixes the user name), "password" (the sign-in password is asked),
    /// "keyPassword" (the private key's password is asked), "staticChallenge" (a code is
    /// asked at each connect; its text is not sent) and "savingAllowed" (passwords may be
    /// kept on the device).
    static func signInObject(_ requirements: SignInRequirements) -> [String: Any] {
        var object: [String: Any] = [
            "userName": requirements.userNameAndPassword,
            "password": requirements.userNameAndPassword,
            "keyPassword": requirements.privateKeyPassword,
            "staticChallenge": requirements.staticChallenge != nil,
            "savingAllowed": requirements.allowsPasswordSave,
        ]
        if requirements.userNameAndPassword, let fixed = requirements.lockedUserName {
            object["fixedUserName"] = fixed
        }
        return object
    }

    static func reasonCode(_ refusal: ProfileRefusal) -> String {
        switch refusal {
        case .notText: "not-text"
        case .empty: "empty"
        case .tooLarge: "too-large"
        case .refersToFiles: "refers-to-files"
        case .needsExternalCertificate: "needs-external-certificate"
        case .unreadable: "unreadable"
        case .unusableDirectives: "unusable-directives"
        case .certificateExpired: "certificate-expired"
        }
    }
}
