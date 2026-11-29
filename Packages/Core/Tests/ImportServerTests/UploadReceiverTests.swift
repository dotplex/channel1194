import AppCore
import CryptoKit
import Foundation
import Shared
import XCTest

@testable import ImportServer

/// The receiving side and the message format, with CryptoKit as the sender.
final class UploadReceiverTests: XCTestCase {
    private let message = UploadMessage(file: Data(Profiles.good.utf8), fileName: "home.ovpn", typedName: "Home")

    func testRoundTrip() throws {
        var receiver = UploadReceiver()
        let upload = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code, message: message)
        guard case .success(let opened) = receiver.open(upload.body) else { return XCTFail("not opened") }
        XCTAssertEqual(opened.message, message)
        // Both sides derive the same answer key.
        let sealed = try UploadReceiver.sealAnswer(UploadAnswer.accepted.json(), with: opened.answerKey)
        XCTAssertEqual(try TestSender.openAnswer(sealed, key: upload.answerKey)["result"] as? String, "accepted")
        XCTAssertEqual(receiver.failedAttempts, 0)
    }

    func testAnswerNonceIsRandom() throws {
        let key = SymmetricKey(size: .bits256)
        let first = try UploadReceiver.sealAnswer(Data("x".utf8), with: key)
        let second = try UploadReceiver.sealAnswer(Data("x".utf8), with: key)
        XCTAssertEqual(first.count, 12 + 1 + 16)
        XCTAssertNotEqual(first.prefix(12), second.prefix(12))
    }

    func testWrongCodeCountsAndExhausts() throws {
        var receiver = UploadReceiver(code: "000123")
        for attempt in 1...UploadProtocol.maximumFailedAttempts {
            let upload = try TestSender.seal(publicKey: receiver.publicKey, code: "000124", message: message)
            XCTAssertEqual(receiver.open(upload.body).failure, .decryption)
            XCTAssertEqual(receiver.failedAttempts, attempt)
        }
        XCTAssertTrue(receiver.isExhausted)
    }

    func testChangedByteFailsDecryption() throws {
        var receiver = UploadReceiver()
        let upload = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code, message: message)
        // A byte in the encapsulated key, in the ciphertext and in the tag.
        for index in [UploadProtocol.headerLength - 1, UploadProtocol.headerLength + 10, upload.body.count - 1] {
            var changed = upload.body
            changed[index] ^= 0x01
            XCTAssertEqual(receiver.open(changed).failure, .decryption, "byte \(index)")
        }
        XCTAssertEqual(receiver.failedAttempts, 3)
    }

    func testOtherKeyIsStaleAndNotCounted() throws {
        var receiver = UploadReceiver()
        let other = UploadReceiver()
        let upload = try TestSender.seal(publicKey: other.publicKey, code: receiver.code, message: message)
        XCTAssertEqual(receiver.open(upload.body).failure, .staleKey)
        XCTAssertEqual(receiver.failedAttempts, 0)
    }

    func testMalformedBodiesAreNotCounted() throws {
        var receiver = UploadReceiver()
        let upload = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code, message: message)
        var otherVersion = upload.body
        otherVersion[0] = 2
        for body in [Data(), Data([1]), upload.body.prefix(UploadProtocol.headerLength + 15), otherVersion] {
            XCTAssertEqual(receiver.open(body).failure, .malformed)
        }
        XCTAssertEqual(receiver.failedAttempts, 0)
        // A slice with a non-zero start index opens like the whole.
        let padded = Data([9, 9]) + upload.body
        guard case .success = receiver.open(padded.dropFirst(2)) else { return XCTFail("slice not opened") }
    }

    func testMessageThatDecryptsButIsMalformed() throws {
        var receiver = UploadReceiver()
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: receiver.publicKey)
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: UploadProtocol.ciphersuite,
                                     info: UploadProtocol.info(code: receiver.code))
        let header = Data([UploadProtocol.version]) + receiver.publicKey
        let body = header + sender.encapsulatedKey + (try sender.seal(Data([1, 0]), authenticating: header))
        XCTAssertEqual(receiver.open(body).failure, .malformed)
        XCTAssertEqual(receiver.failedAttempts, 0)
    }

    func testMessageFormat() throws {
        let encoded = message.encoded()
        XCTAssertEqual(encoded.prefix(3), Data([1, 0, 9]))
        XCTAssertEqual(try UploadMessage.decode(encoded), message)
        // Trailing bytes, a short file, an invalid name, another version.
        XCTAssertThrowsError(try UploadMessage.decode(encoded + Data([0])))
        XCTAssertThrowsError(try UploadMessage.decode(encoded.dropLast()))
        XCTAssertThrowsError(try UploadMessage.decode(Data([1, 0, 1, 0xFF, 0, 0, 0, 0, 0, 0])))
        XCTAssertThrowsError(try UploadMessage.decode(Data([2]) + encoded.dropFirst()))
        // A name longer than the limit.
        let long = Data([1, 0x04, 0x01]) + Data(repeating: 0x61, count: 1025) + Data([0, 0, 0, 0, 0, 0])
        XCTAssertThrowsError(try UploadMessage.decode(long))
        // Random input never crashes.
        var generator = SeededGenerator(seed: 7)
        for _ in 0..<2000 {
            let length = Int.random(in: 0..<64, using: &generator)
            let bytes = Data((0..<length).map { _ in UInt8.random(in: 0...255, using: &generator) })
            _ = try? UploadMessage.decode(bytes)
        }
    }

    func testCodes() {
        for _ in 0..<500 {
            let code = UploadReceiver.randomCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isASCII) && code.allSatisfy(\.isNumber), code)
        }
        XCTAssertEqual(ImportSession.Invitation(address: "http://192.0.2.23:8080", code: "048291").spacedCode, "048 291")
        XCTAssertEqual(ImportSession.Invitation(address: "http://192.0.2.23:8080", code: "048291").qrText,
                       "http://192.0.2.23:8080#048291")
    }

    func testAnswerJSON() throws {
        func object(_ answer: UploadAnswer) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: answer.json()) as? [String: Any] ?? [:]
        }
        XCTAssertEqual(try object(.accepted) as NSDictionary, ["result": "accepted"])
        XCTAssertEqual(try object(.refused(.refersToFiles(["ca.crt", "ta.key"]))) as NSDictionary,
                       ["result": "refused", "reason": "refers-to-files", "files": ["ca.crt", "ta.key"]])
        XCTAssertEqual(try object(.refused(.unreadable(message: "bad \"quote\""))) as NSDictionary,
                       ["result": "refused", "reason": "unreadable", "message": "bad \"quote\""])
        XCTAssertEqual(try object(.refused(.needsExternalCertificate))["reason"] as? String, "needs-external-certificate")
        XCTAssertEqual(try object(.refused(.certificateExpired(expiry: Date(timeIntervalSince1970: 1_740_225_600))))
                       as NSDictionary,
                       ["result": "refused", "reason": "certificate-expired", "expiry": "2025-02-22T12:00:00Z"])
        XCTAssertEqual(try object(.refused(.unusableDirectives(["ping", "verify-hash"]))) as NSDictionary,
                       ["result": "refused", "reason": "unusable-directives", "directives": ["ping", "verify-hash"]])
        XCTAssertEqual(try object(.refusedCredentials) as NSDictionary, ["result": "refused", "reason": "invalid-sign-in"])
        // A profile that asks for nothing gets the plain answer.
        XCTAssertEqual(try object(.acceptedProfile(.certificate)) as NSDictionary, ["result": "accepted"])
        XCTAssertEqual(try object(.acceptedProfile(SignInRequirements(embeddedCredentials: true))) as NSDictionary,
                       ["result": "accepted"])
        let challenge = SignInRequirements(userNameAndPassword: true, lockedUserName: "alice",
                                           staticChallenge: StaticChallenge(text: "Secret question text", echo: true),
                                           privateKeyPassword: true, allowsPasswordSave: false)
        XCTAssertEqual(try object(.acceptedProfile(challenge)) as NSDictionary, [
            "result": "accepted",
            "signIn": ["userName": true, "fixedUserName": "alice", "password": true, "keyPassword": true,
                       "staticChallenge": true, "savingAllowed": false],
        ])
        XCTAssertFalse(String(decoding: UploadAnswer.acceptedProfile(challenge).json(), as: UTF8.self)
            .contains("Secret question text"))
    }

    // MARK: Sign-in details

    func testCredentialsMessageFormat() throws {
        let cases = [
            CredentialsMessage(),
            CredentialsMessage(userName: "", password: "", privateKeyPassword: ""),
            CredentialsMessage(userName: "jane", password: nil, privateKeyPassword: "kéy ✓"),
            CredentialsMessage(userName: "Jürgen 日本", password: "pässwörd 🔑", privateKeyPassword: nil),
            CredentialsMessage(userName: String(repeating: "é", count: 512), password: String(repeating: "🔑", count: 512)),
        ]
        for message in cases {
            let encoded = message.encoded()
            XCTAssertEqual(encoded.first, UploadProtocol.credentialsVersion)
            XCTAssertEqual(encoded.count % UploadProtocol.credentialsBlockLength, 0)
            XCTAssertEqual(try CredentialsMessage.decode(encoded), message)
        }
        // Absent and empty differ on the wire.
        XCTAssertEqual(CredentialsMessage().encoded().prefix(4), Data([2, 0, 0, 0]))
        XCTAssertEqual(CredentialsMessage(userName: "", password: "", privateKeyPassword: "").encoded().prefix(10),
                       Data([2, 1, 0, 0, 1, 0, 0, 1, 0, 0]))
        XCTAssertEqual(CredentialsMessage(userName: "ab").encoded().prefix(8), Data([2, 1, 0, 2, 0x61, 0x62, 0, 0]))
        // The length does not depend on the values within one block.
        XCTAssertEqual(CredentialsMessage().encoded().count, CredentialsMessage(userName: "jane", password: "x").encoded().count)

        let encoded = CredentialsMessage(userName: "jane", password: "secret").encoded()
        // A padding byte that is not zero, padding cut short, extra padding, another
        // presence byte, an invalid UTF-8 value, a value longer than allowed in bytes.
        var dirty = encoded
        dirty[dirty.endIndex - 1] = 1
        XCTAssertThrowsError(try CredentialsMessage.decode(dirty))
        XCTAssertThrowsError(try CredentialsMessage.decode(encoded.dropLast()))
        XCTAssertThrowsError(try CredentialsMessage.decode(encoded + Data(count: 256)))
        XCTAssertThrowsError(try CredentialsMessage.decode(Data([2, 2]) + Data(count: 254)))
        XCTAssertThrowsError(try CredentialsMessage.decode(Data([2, 1, 0, 1, 0xFF, 0, 0]) + Data(count: 249)))
        let tooLong = Data([2, 1, 0x08, 0x01]) + Data(repeating: 0x61, count: 2049) + Data([0, 0])
        XCTAssertThrowsError(try CredentialsMessage.decode(tooLong + Data(count: (256 - tooLong.count % 256) % 256)))
        // Random input never crashes.
        var generator = SeededGenerator(seed: 11)
        for _ in 0..<2000 {
            let length = Int.random(in: 0..<300, using: &generator)
            let bytes = Data([2] + (0..<length).map { _ in UInt8.random(in: 0...3, using: &generator) })
            _ = try? CredentialsMessage.decode(bytes)
        }
    }

    func testProfileAndCredentialsCannotBeConfused() throws {
        let credentials = CredentialsMessage(userName: "jane", password: "secret")
        XCTAssertThrowsError(try UploadMessage.decode(credentials.encoded()))
        XCTAssertThrowsError(try CredentialsMessage.decode(message.encoded()))

        var receiver = UploadReceiver()
        let profileUpload = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code, message: message)
        let credentialsUpload = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code,
                                                    credentials: credentials)
        XCTAssertEqual(UploadReceiver.kind(of: profileUpload.body), .profile)
        XCTAssertEqual(UploadReceiver.kind(of: credentialsUpload.body), .credentials)
        XCTAssertNil(UploadReceiver.kind(of: Data([3])))
        XCTAssertNil(UploadReceiver.kind(of: Data()))
        // Each opens only as its own kind; the other is malformed and not counted.
        XCTAssertEqual(receiver.openCredentials(profileUpload.body).failure, .malformed)
        XCTAssertEqual(receiver.open(credentialsUpload.body).failure, .malformed)
        XCTAssertEqual(receiver.failedAttempts, 0)
        guard case .success(let opened) = receiver.openCredentials(credentialsUpload.body) else {
            return XCTFail("not opened")
        }
        XCTAssertEqual(opened.message, credentials)
        XCTAssertEqual(opened.answerKey.withUnsafeBytes { Data($0) }, credentialsUpload.answerKey.withUnsafeBytes { Data($0) })
        // Relabelling the body changes the additional data, so it no longer decrypts.
        var relabelled = credentialsUpload.body
        relabelled[relabelled.startIndex] = UploadProtocol.version
        XCTAssertEqual(receiver.open(relabelled).failure, .decryption)
        // A profile message sealed in a sign-in envelope decrypts but is no sign-in message.
        let wrapped = try TestSender.seal(publicKey: receiver.publicKey, code: receiver.code,
                                          version: UploadProtocol.credentialsVersion, plaintext: message.encoded())
        XCTAssertEqual(receiver.openCredentials(wrapped.body).failure, .malformed)
        XCTAssertTrue(receiver.isSealedToThisKey(credentialsUpload.body))
        XCTAssertFalse(UploadReceiver().isSealedToThisKey(credentialsUpload.body))
    }

    func testUnusableCredentialsAreRefused() {
        XCTAssertTrue(CredentialsMessage().isAcceptable)
        XCTAssertTrue(CredentialsMessage(userName: "", password: "", privateKeyPassword: "").isAcceptable)
        XCTAssertTrue(CredentialsMessage(userName: "Jürgen", password: "with space ✓ 🔑", privateKeyPassword: "x").isAcceptable)
        XCTAssertTrue(CredentialsMessage(password: String(repeating: "🔑", count: 512)).isAcceptable)
        XCTAssertFalse(CredentialsMessage(password: String(repeating: "a", count: 513)).isAcceptable)
        XCTAssertFalse(CredentialsMessage(userName: String(repeating: "é", count: 513)).isAcceptable)
        XCTAssertFalse(CredentialsMessage(privateKeyPassword: String(repeating: "a", count: 513)).isAcceptable)
        for control in ["\n", "\r", "\t", "\u{0}", "\u{7F}", "\u{85}", "\u{1B}"] {
            XCTAssertFalse(CredentialsMessage(userName: "a\(control)b").isAcceptable, control.debugDescription)
            XCTAssertFalse(CredentialsMessage(password: "a\(control)b").isAcceptable, control.debugDescription)
            XCTAssertFalse(CredentialsMessage(privateKeyPassword: control).isAcceptable, control.debugDescription)
        }
    }

    func testCredentialsKeepOnlyWhatTheProfileAsksFor() {
        let all = CredentialsMessage(userName: "jane", password: "secret", privateKeyPassword: "key")
        XCTAssertEqual(all.credentials(for: SignInRequirements(userNameAndPassword: true)),
                       StoredCredentials(userName: "jane", password: "secret"))
        XCTAssertEqual(all.credentials(for: SignInRequirements(userNameAndPassword: true, allowsPasswordSave: false)),
                       StoredCredentials(userName: "jane"))
        XCTAssertEqual(all.credentials(for: SignInRequirements(userNameAndPassword: true, lockedUserName: "alice")),
                       StoredCredentials(password: "secret"))
        XCTAssertEqual(all.credentials(for: SignInRequirements(clientCertificate: true, privateKeyPassword: true)),
                       StoredCredentials(privateKeyPassword: "key"))
        XCTAssertEqual(all.credentials(for: SignInRequirements(userNameAndPassword: true, privateKeyPassword: true)),
                       StoredCredentials(userName: "jane", password: "secret", privateKeyPassword: "key"))
        XCTAssertNil(all.credentials(for: .certificate))
        XCTAssertNil(all.credentials(for: SignInRequirements(privateKeyPassword: true, allowsPasswordSave: false)))
        XCTAssertNil(CredentialsMessage().credentials(for: SignInRequirements(userNameAndPassword: true)))
        // Empty stays empty: absent and empty are not the same.
        XCTAssertEqual(CredentialsMessage(userName: "jane", password: "").credentials(for: SignInRequirements(userNameAndPassword: true)),
                       StoredCredentials(userName: "jane", password: ""))
    }

    func testCredentialsAreRedacted() {
        let message = CredentialsMessage(userName: "secret-user", password: "secret-password", privateKeyPassword: nil)
        var dumped = ""
        dump(message, to: &dumped)
        for text in [message.description, message.debugDescription, String(reflecting: message), "\(message)", dumped] {
            XCTAssertFalse(text.contains("secret"), text)
        }
        XCTAssertEqual(message.description, "CredentialsMessage(userName: set, password: set, privateKeyPassword: none)")
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

/// A deterministic generator for fuzzing (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
