import Foundation
import XCTest

@testable import Shared

final class ProfileTests: XCTestCase {
    private func sample() -> Profile {
        Profile(name: "Example", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP",
                added: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testProviderConfigurationRoundTrip() throws {
        let profile = sample()
        let dictionary = profile.providerConfiguration
        XCTAssertTrue(PropertyListSerialization.propertyList(dictionary, isValidFor: .binary))
        XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile)
    }

    func testRoundTripThroughPropertyListData() throws {
        let profile = sample()
        let data = try PropertyListSerialization.data(fromPropertyList: profile.providerConfiguration, format: .binary, options: 0)
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile)
    }

    func testDeviceIdentifierIsFreshPerProfile() {
        let a = sample()
        let b = sample()
        XCTAssertNotEqual(a.deviceIdentifier, b.deviceIdentifier)
        XCTAssertNotNil(UUID(uuidString: a.deviceIdentifier))
        XCTAssertEqual(a.secretKey, a.id.uuidString)
    }

    func testMissingKeysFail() {
        let dictionary = sample().providerConfiguration
        for key in dictionary.keys {
            var damaged = dictionary
            damaged.removeValue(forKey: key)
            XCTAssertThrowsError(try Profile(providerConfiguration: damaged), "without \(key)")
        }
        XCTAssertThrowsError(try Profile(providerConfiguration: [:]))
    }

    func testWrongTypesFail() {
        let dictionary = sample().providerConfiguration
        let wrong: [String: Any] = [
            "formatVersion": "1",
            "id": "not a uuid",
            "name": 5,
            "serverHost": Data(),
            "serverPort": true,
            "transportProtocol": [1],
            "added": "yesterday",
            "deviceIdentifier": "",
            "signIn": "password",
        ]
        for (key, value) in wrong {
            var damaged = dictionary
            damaged[key] = value
            XCTAssertThrowsError(try Profile(providerConfiguration: damaged), "\(key) = \(value)") { error in
                XCTAssertEqual(error as? ProfileDecodingError, .invalidValue(key: key))
            }
        }
        var fractional = dictionary
        fractional["serverPort"] = 1194.5
        XCTAssertThrowsError(try Profile(providerConfiguration: fractional))
        var outOfRange = dictionary
        outOfRange["serverPort"] = 70000
        XCTAssertThrowsError(try Profile(providerConfiguration: outOfRange))
    }

    func testCertificateValidityRoundTrip() throws {
        var profile = sample()
        profile.certificateValidity = CertificateValidity(notBefore: Date(timeIntervalSince1970: 1_735_689_600),
                                                          notAfter: Date(timeIntervalSince1970: 1_740_225_600))
        let dictionary = profile.providerConfiguration
        XCTAssertEqual(dictionary["formatVersion"] as? Int, 3, "the optional keys need no new version")
        XCTAssertEqual(dictionary["certificateNotBefore"] as? Double,
                       Date(timeIntervalSince1970: 1_735_689_600).timeIntervalSinceReferenceDate)
        XCTAssertEqual(dictionary["certificateNotAfter"] as? Double,
                       Date(timeIntervalSince1970: 1_740_225_600).timeIntervalSinceReferenceDate)
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        let read = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(try Profile(providerConfiguration: read), profile)
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile)), profile)

        // Without the keys, with one of them, or with a wrong type, the dates are unknown and
        // the profile is still read.
        XCTAssertNil(sample().providerConfiguration["certificateNotBefore"])
        XCTAssertNil(try Profile(providerConfiguration: sample().providerConfiguration).certificateValidity)
        for (key, value) in [("certificateNotBefore", nil), ("certificateNotAfter", nil),
                             ("certificateNotAfter", "2025-02-22"), ("certificateNotBefore", true),
                             ("certificateNotAfter", Double.nan)] as [(String, Any?)] {
            var damaged = dictionary
            damaged[key] = value
            XCTAssertNil(try Profile(providerConfiguration: damaged).certificateValidity, "\(key) = \(String(describing: value))")
        }
    }

    func testCertificateValidityStatus() {
        let validity = CertificateValidity(notBefore: Date(timeIntervalSinceReferenceDate: 100),
                                           notAfter: Date(timeIntervalSinceReferenceDate: 200))
        XCTAssertEqual(validity.status(at: Date(timeIntervalSinceReferenceDate: 99.9)), .notYetValid)
        XCTAssertEqual(validity.status(at: Date(timeIntervalSinceReferenceDate: 100)), .valid)
        XCTAssertEqual(validity.status(at: Date(timeIntervalSinceReferenceDate: 150)), .valid)
        XCTAssertEqual(validity.status(at: Date(timeIntervalSinceReferenceDate: 200)), .valid)
        XCTAssertEqual(validity.status(at: Date(timeIntervalSinceReferenceDate: 200.1)), .expired)
        XCTAssertNil(validity.failureReason(at: Date(timeIntervalSinceReferenceDate: 150)))
        XCTAssertEqual(validity.failureReason(at: Date(timeIntervalSinceReferenceDate: 300)), .clientCertificateExpired)
        XCTAssertEqual(validity.failureReason(at: Date(timeIntervalSinceReferenceDate: 0)), .clientCertificateNotYetValid)
    }

    /// Version 3 writes dates as numbers, because tvOS drops a provider configuration that
    /// contains a date; they read back exactly.
    func testDatesAreWrittenAsNumbers() throws {
        var profile = sample()
        profile.added = Date(timeIntervalSinceReferenceDate: 812_345_678.123_456_7)
        profile.certificateValidity = CertificateValidity(notBefore: Date(timeIntervalSinceReferenceDate: -0.25),
                                                          notAfter: Date(timeIntervalSinceReferenceDate: 1e9 + 0.1))
        let dictionary = profile.providerConfiguration
        XCTAssertEqual(dictionary["formatVersion"] as? Int, 3)
        for key in ["added", "certificateNotBefore", "certificateNotAfter"] {
            XCTAssertFalse(dictionary[key] is Date, key)
            XCTAssertNotNil(dictionary[key] as? Double, key)
        }
        XCTAssertEqual(dictionary["added"] as? Double, 812_345_678.123_456_7)
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        let read = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(try Profile(providerConfiguration: read), profile)
        XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile)
        // A whole number of seconds reads as well.
        var whole = dictionary
        whole["added"] = 800_000_000
        XCTAssertEqual(try Profile(providerConfiguration: whole).added, Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    /// Versions 1 and 2 of the format store dates as dates, version 3 as seconds since the
    /// reference date; either form reads at any version. A boolean is not a date.
    func testDatesOfEarlierVersionsAreRead() throws {
        var profile = sample()
        profile.certificateValidity = CertificateValidity(notBefore: Date(timeIntervalSince1970: 1_735_689_600),
                                                          notAfter: Date(timeIntervalSince1970: 1_740_225_600))
        for version in 1...3 {
            var dictionary = profile.providerConfiguration
            dictionary["formatVersion"] = version
            if version == 1 { dictionary["signIn"] = "certificate" }
            dictionary["added"] = profile.added
            dictionary["certificateNotBefore"] = profile.certificateValidity?.notBefore
            dictionary["certificateNotAfter"] = profile.certificateValidity?.notAfter
            XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile, "version \(version)")
        }
        var dictionary = profile.providerConfiguration
        dictionary["formatVersion"] = 2
        XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile)
        for value in [true, Double.infinity] as [Any] {
            dictionary["added"] = value
            XCTAssertThrowsError(try Profile(providerConfiguration: dictionary), "added = \(value)") { error in
                XCTAssertEqual(error as? ProfileDecodingError, .invalidValue(key: "added"))
            }
        }
    }

    /// What the provider configuration may hold: only values tvOS stores.
    func testProviderConfigurationHoldsOnlyStorableValues() {
        var profile = sample()
        profile.certificateValidity = CertificateValidity(notBefore: Date(timeIntervalSince1970: 1_735_689_600),
                                                          notAfter: Date(timeIntervalSince1970: 1_740_225_600))
        profile.signIn = SignInRequirements(clientCertificate: true, userNameAndPassword: true, lockedUserName: "alice",
                                            staticChallenge: StaticChallenge(text: "Enter your PIN", echo: true),
                                            privateKeyPassword: true)
        XCTAssertTrue(Profile.isStorable(providerConfiguration: profile.providerConfiguration))
        XCTAssertTrue(Profile.isStorable(providerConfiguration: sample().providerConfiguration))

        let storable: [String: Any] = ["s": "text", "i": 5, "d": 1.5, "b": true, "data": Data([1, 2]),
                                       "a": [1, "two", [false]], "n": ["x": ["y": Data()]]]
        XCTAssertTrue(Profile.isStorable(providerConfiguration: storable))
        XCTAssertTrue(Profile.isStorable(providerConfiguration: [:]))
        let unstorable: [[String: Any]] = [
            ["added": Date()],
            ["outer": ["inner": Date()]],
            ["outer": ["inner": [1, Date()]]],
            ["list": [["deep": [Date()]]]],
            ["id": UUID()],
            ["null": NSNull()],
            ["keys": [1: "a"]],
        ]
        for dictionary in unstorable {
            XCTAssertFalse(Profile.isStorable(providerConfiguration: dictionary), "\(dictionary)")
        }
        var withDate = profile.providerConfiguration
        withDate["added"] = profile.added
        XCTAssertFalse(Profile.isStorable(providerConfiguration: withDate))
    }

    func testNewerVersionIsReported() {
        var dictionary = sample().providerConfiguration
        dictionary["formatVersion"] = 4
        XCTAssertThrowsError(try Profile(providerConfiguration: dictionary)) { error in
            XCTAssertEqual(error as? ProfileDecodingError, .unsupportedVersion(4))
        }
        dictionary["formatVersion"] = 0
        XCTAssertThrowsError(try Profile(providerConfiguration: dictionary))
    }

    func testSignInRoundTripForEveryField() throws {
        let variants: [SignInRequirements] = [
            .certificate,
            SignInRequirements(),
            SignInRequirements(clientCertificate: true, userNameAndPassword: true, lockedUserName: "üser-ñame ✓",
                               staticChallenge: StaticChallenge(text: "Enter your PIN", echo: true),
                               privateKeyPassword: true, allowsPasswordSave: false),
            SignInRequirements(userNameAndPassword: true, lockedUserName: "",
                               staticChallenge: StaticChallenge(text: "", echo: false)),
            SignInRequirements(clientCertificate: true, embeddedCredentials: true),
        ]
        for signIn in variants {
            var profile = sample()
            profile.signIn = signIn
            let dictionary = profile.providerConfiguration
            XCTAssertEqual(dictionary["formatVersion"] as? Int, 3)
            let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
            let read = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            XCTAssertEqual(try Profile(providerConfiguration: read), profile, "\(signIn)")
        }
    }

    func testDamagedSignInFails() {
        var profile = sample()
        profile.signIn = SignInRequirements(userNameAndPassword: true, lockedUserName: "alice",
                                            staticChallenge: StaticChallenge(text: "PIN", echo: true))
        let dictionary = profile.providerConfiguration
        let signIn = dictionary["signIn"] as? [String: Any] ?? [:]
        let required = ["clientCertificate", "userNameAndPassword", "embeddedCredentials", "privateKeyPassword",
                        "allowsPasswordSave", "staticChallengeEcho"]
        for key in required {
            var damaged = signIn
            damaged.removeValue(forKey: key)
            var outer = dictionary
            outer["signIn"] = damaged
            XCTAssertThrowsError(try Profile(providerConfiguration: outer), "without \(key)") { error in
                XCTAssertEqual(error as? ProfileDecodingError, .invalidValue(key: "signIn.\(key)"))
            }
            // A number is not a boolean.
            damaged[key] = 1
            outer["signIn"] = damaged
            XCTAssertThrowsError(try Profile(providerConfiguration: outer), "\(key) = 1")
        }
        for key in ["lockedUserName", "staticChallengeText"] {
            var damaged = signIn
            damaged[key] = 5
            var outer = dictionary
            outer["signIn"] = damaged
            XCTAssertThrowsError(try Profile(providerConfiguration: outer), "\(key) = 5") { error in
                XCTAssertEqual(error as? ProfileDecodingError, .invalidValue(key: "signIn.\(key)"))
            }
        }
        // Optional values may be missing.
        var minimal = signIn
        for key in ["lockedUserName", "staticChallengeText", "staticChallengeEcho"] { minimal.removeValue(forKey: key) }
        var outer = dictionary
        outer["signIn"] = minimal
        XCTAssertEqual(try Profile(providerConfiguration: outer).signIn, SignInRequirements(userNameAndPassword: true))
        // Version 2 does not take the string of version 1.
        outer["signIn"] = "certificate"
        XCTAssertThrowsError(try Profile(providerConfiguration: outer))
    }

    func testVersionOneReadsAsCertificate() throws {
        let profile = sample()
        var dictionary = profile.providerConfiguration
        dictionary["formatVersion"] = 1
        dictionary["signIn"] = "certificate"
        XCTAssertEqual(try Profile(providerConfiguration: dictionary), profile)
        XCTAssertEqual(try Profile(providerConfiguration: dictionary).signIn, .certificate)
        dictionary["signIn"] = profile.providerConfiguration["signIn"]
        XCTAssertThrowsError(try Profile(providerConfiguration: dictionary)) { error in
            XCTAssertEqual(error as? ProfileDecodingError, .invalidValue(key: "signIn"))
        }
    }

    func testDerivedRequirements() {
        XCTAssertFalse(SignInRequirements.certificate.asksForAnything)
        XCTAssertFalse(SignInRequirements.certificate.canSavePasswords)
        XCTAssertFalse(SignInRequirements.certificate.needsInputAtEveryConnect)
        let challenge = SignInRequirements(userNameAndPassword: true, staticChallenge: StaticChallenge(text: "PIN", echo: false))
        XCTAssertTrue(challenge.asksForAnything)
        XCTAssertTrue(challenge.canSavePasswords)
        XCTAssertTrue(challenge.needsInputAtEveryConnect)
        let keyOnly = SignInRequirements(clientCertificate: true, privateKeyPassword: true, allowsPasswordSave: false)
        XCTAssertTrue(keyOnly.asksForAnything)
        XCTAssertFalse(keyOnly.canSavePasswords)
        XCTAssertTrue(keyOnly.needsInputAtEveryConnect)
        let embedded = SignInRequirements(embeddedCredentials: true, allowsPasswordSave: false)
        XCTAssertFalse(embedded.asksForAnything)
        XCTAssertFalse(embedded.needsInputAtEveryConnect)
    }

    func testCredentialsKey() {
        let profile = sample()
        XCTAssertEqual(profile.credentialsKey, profile.id.uuidString + ".credentials")
        XCTAssertEqual(Profile.identifier(inCredentialsKey: profile.credentialsKey), profile.id)
        XCTAssertNil(Profile.identifier(inCredentialsKey: profile.id.uuidString))
        XCTAssertNil(Profile.identifier(inCredentialsKey: "x.credentials"))
    }
}

final class SignInValueTests: XCTestCase {
    private let secrets = ["üser-ñame ✓", "pässwörd 🔑", "123456", "key-secret"]

    func testStoredCredentialsRoundTrip() throws {
        let variants = [
            StoredCredentials(userName: "üser-ñame ✓", password: "pässwörd 🔑", privateKeyPassword: "key-secret"),
            StoredCredentials(),
            StoredCredentials(userName: "", password: "", privateKeyPassword: ""),
            StoredCredentials(userName: "alice"),
            StoredCredentials(privateKeyPassword: "key-secret"),
        ]
        for credentials in variants {
            XCTAssertEqual(StoredCredentials.decode(try credentials.encoded()), credentials)
        }
        XCTAssertNil(StoredCredentials.decode(Data("garbage".utf8)))
        let newer = try VersionedCoding.encode(variants[0], version: StoredCredentials.formatVersion + 1)
        XCTAssertNil(StoredCredentials.decode(newer))
        XCTAssertTrue(StoredCredentials().isEmpty)
        XCTAssertTrue(StoredCredentials(userName: "", password: "").isEmpty)
        XCTAssertFalse(StoredCredentials(userName: "a").isEmpty)
        XCTAssertFalse(StoredCredentials(userName: "a", password: "").hasPassword)
        XCTAssertTrue(StoredCredentials(privateKeyPassword: "k").hasPassword)
    }

    func testSessionSignInRoundTrip() {
        let variants = [
            SessionSignIn(userName: "üser-ñame ✓", password: "pässwörd 🔑", staticChallengeResponse: "123456",
                          privateKeyPassword: "key-secret"),
            SessionSignIn(userName: "", password: ""),
            SessionSignIn(staticChallengeResponse: "123456"),
            SessionSignIn(privateKeyPassword: ""),
        ]
        for signIn in variants {
            let options = signIn.startOptions
            XCTAssertTrue(options.values.allSatisfy { $0 is NSString })
            XCTAssertEqual(SessionSignIn(startOptions: options), signIn)
            // Other options do not disturb it.
            XCTAssertEqual(SessionSignIn(startOptions: options.merging(["other": 1 as NSNumber]) { $1 }), signIn)
        }
        XCTAssertEqual(SessionSignIn().startOptions, [:])
        XCTAssertNil(SessionSignIn(startOptions: nil))
        XCTAssertNil(SessionSignIn(startOptions: [:]))
        XCTAssertNil(SessionSignIn(startOptions: ["other": "x" as NSString]))
        XCTAssertNil(SessionSignIn(startOptions: SessionSignIn().startOptions))
    }

    func testDescriptionsAreRedacted() {
        let stored = StoredCredentials(userName: secrets[0], password: secrets[1], privateKeyPassword: secrets[3])
        let session = SessionSignIn(userName: secrets[0], password: secrets[1], staticChallengeResponse: secrets[2],
                                    privateKeyPassword: secrets[3])
        var dumped = ""
        dump(stored, to: &dumped)
        dump(session, to: &dumped)
        let texts = [String(describing: stored), String(reflecting: stored), "\(stored)",
                     String(describing: session), String(reflecting: session), "\(session)",
                     String(describing: Optional(stored)), String(describing: [session]), dumped]
        for text in texts {
            for secret in secrets {
                XCTAssertFalse(text.contains(secret), "a value in a description")
            }
        }
        XCTAssertEqual(String(describing: StoredCredentials(userName: "a")),
                       "StoredCredentials(userName: set, password: none, privateKeyPassword: none)")
    }
}

final class SecretStoreTests: XCTestCase {
    func testInMemoryStore() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.data(for: "a"))
        XCTAssertEqual(try store.allKeys(), [])

        try store.setData(Data("one".utf8), for: "a")
        try store.setData(Data("two".utf8), for: "b")
        XCTAssertEqual(try store.data(for: "a"), Data("one".utf8))
        XCTAssertEqual(Set(try store.allKeys()), ["a", "b"])

        try store.setData(Data("three".utf8), for: "a")
        XCTAssertEqual(try store.data(for: "a"), Data("three".utf8))

        try store.removeData(for: "a")
        try store.removeData(for: "missing")
        XCTAssertNil(try store.data(for: "a"))
        XCTAssertEqual(try store.allKeys(), ["b"])
    }

    func testInMemoryStoreFromManyThreads() throws {
        let store = InMemorySecretStore()
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            try? store.setData(Data([UInt8(index % 256)]), for: "key\(index % 10)")
            _ = try? store.data(for: "key\(index % 7)")
        }
        XCTAssertEqual(try store.allKeys().count, 10)
    }

    func testKeychainStoreKeepsItsParameters() {
        let store = KeychainSecretStore(service: "service", accessGroup: "group")
        XCTAssertEqual(store.service, "service")
        XCTAssertEqual(store.accessGroup, "group")
        XCTAssertNil(KeychainSecretStore(service: "service").accessGroup)
    }
}

final class TunnelFailureTests: XCTestCase {
    func testNSErrorRoundTripForEveryReason() throws {
        for reason in TunnelFailure.Reason.allCases {
            for detail in [nil, "AUTH_FAILED: example"] {
                let failure = TunnelFailure(reason, detail: detail)
                let error = failure as NSError
                XCTAssertEqual(error.domain, TunnelFailure.errorDomain)
                XCTAssertEqual(error.code, reason.rawValue)
                XCTAssertTrue(PropertyListSerialization.propertyList(error.userInfo, isValidFor: .binary))

                // What the system does with it: code and userInfo, rebuilt elsewhere.
                let data = try PropertyListSerialization.data(fromPropertyList: error.userInfo, format: .binary, options: 0)
                let userInfo = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
                let rebuilt = NSError(domain: error.domain, code: error.code, userInfo: userInfo)
                XCTAssertEqual(TunnelFailure(error: rebuilt), failure)
            }
        }
    }

    func testStableCodes() {
        XCTAssertEqual(TunnelFailure.Reason.other.rawValue, 0)
        XCTAssertEqual(TunnelFailure.Reason.profileNotFound.rawValue, 1)
        XCTAssertEqual(TunnelFailure.Reason.networkUnavailable.rawValue, 9)
        XCTAssertEqual(TunnelFailure.Reason.credentialsRequired.rawValue, 12)
        XCTAssertEqual(TunnelFailure.Reason.cancelled.rawValue, 13)
        XCTAssertEqual(TunnelFailure.Reason.credentialsRejected.rawValue, 14)
        XCTAssertEqual(TunnelFailure.Reason.privateKeyPasswordRejected.rawValue, 15)
        XCTAssertEqual(TunnelFailure.Reason.unsupportedSignIn.rawValue, 16)
        XCTAssertEqual(TunnelFailure.Reason.clientCertificateExpired.rawValue, 17)
        XCTAssertEqual(TunnelFailure.Reason.clientCertificateNotYetValid.rawValue, 18)
        XCTAssertEqual(Set(TunnelFailure.Reason.allCases.map(\.rawValue)).count, TunnelFailure.Reason.allCases.count)
    }

    func testForeignAndUnknownErrors() {
        XCTAssertNil(TunnelFailure(error: NSError(domain: NSURLErrorDomain, code: 1)))
        let unknown = NSError(domain: TunnelFailure.errorDomain, code: 999, userInfo: [TunnelFailure.detailKey: 42])
        XCTAssertEqual(TunnelFailure(error: unknown), TunnelFailure(.other))
        XCTAssertNil(TunnelFailure(.other, detail: "").detail)
    }

    func testCodableToleratesUnknownReason() throws {
        let failure = TunnelFailure(.tlsFailure, detail: "TLS_VERSION_MIN")
        let data = try PropertyListEncoder().encode(failure)
        XCTAssertEqual(try PropertyListDecoder().decode(TunnelFailure.self, from: data), failure)
        let unknown = try PropertyListEncoder().encode(["reason": 77])
        XCTAssertEqual(try PropertyListDecoder().decode(TunnelFailure.self, from: unknown).reason, .other)
    }
}

final class TunnelMessageTests: XCTestCase {
    private func sampleStatus() -> TunnelStatus {
        TunnelStatus(phase: .running, step: .connected, connectedSince: Date(timeIntervalSince1970: 1_700_000_000),
                     serverHost: "vpn.example.net", tunnelAddressIPv4: "10.8.0.2", tunnelAddressIPv6: "fd00:8::2",
                     bytesReceived: 12_345, bytesSent: 678, lastFailure: TunnelFailure(.serverTimeout, detail: "x"))
    }

    private func samplePage() -> LogPage {
        LogPage(sessionID: UUID(), sessionStart: Date(timeIntervalSince1970: 1_700_000_000),
                entries: [LogEntry(sequence: 4, date: Date(timeIntervalSince1970: 1_700_000_001), kind: .event, text: "Connected"),
                          LogEntry(sequence: 5, date: Date(timeIntervalSince1970: 1_700_000_002), kind: .detail, text: "raw")],
                hasMore: true, nextAfter: 5, oldestSequence: 1)
    }

    func testRequestRoundTrip() {
        for request in [TunnelRequest.status, .log(after: 0), .log(after: 123_456)] {
            XCTAssertEqual(TunnelRequest.decode(request.encoded()), .request(request))
        }
    }

    func testReplyRoundTrip() {
        for reply in [TunnelReply.status(sampleStatus()),
                      .status(TunnelStatus(phase: .starting, step: .preparing)),
                      .log(samplePage()),
                      .unsupported(supportedVersion: 1)] {
            XCTAssertEqual(TunnelReply.decode(reply.encoded()), reply)
        }
    }

    func testNewerRequestIsUnsupported() throws {
        struct Future: Codable { var kind: String; var extra: [Int] }
        let data = try VersionedCoding.encode(Future(kind: "traffic", extra: [1, 2]), version: tunnelMessageVersion + 1)
        XCTAssertEqual(TunnelRequest.decode(data), .unsupported(version: tunnelMessageVersion + 1))
        // A newer reply is not read.
        XCTAssertNil(TunnelReply.decode(data))
    }

    func testUnknownKindsAreRejected() throws {
        struct Body: Codable { var kind: String; var after: UInt64? }
        XCTAssertNil(TunnelRequest.decode(try VersionedCoding.encode(Body(kind: "traffic"), version: tunnelMessageVersion)))
        XCTAssertNil(TunnelRequest.decode(try VersionedCoding.encode(Body(kind: "log"), version: tunnelMessageVersion)),
                     "log without after")
        XCTAssertNil(TunnelReply.decode(try VersionedCoding.encode(Body(kind: "status"), version: tunnelMessageVersion)),
                     "status without a status")
        XCTAssertNil(TunnelRequest.decode(try VersionedCoding.encode(Body(kind: "status"), version: 0)))
    }

    func testGarbageAndTruncationsNeverDecode() {
        XCTAssertNil(TunnelRequest.decode(Data()))
        XCTAssertNil(TunnelReply.decode(Data()))
        XCTAssertNil(TunnelRequest.decode(Data("status".utf8)))
        let request = TunnelRequest.log(after: 77).encoded()
        let reply = TunnelReply.status(sampleStatus()).encoded()
        for length in 0..<request.count {
            XCTAssertNil(TunnelRequest.decode(request.prefix(length)), "request cut at \(length)")
        }
        for length in 0..<reply.count {
            XCTAssertNil(TunnelReply.decode(reply.prefix(length)), "reply cut at \(length)")
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var bytes = [UInt8](reply)
            for _ in 0..<4 {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            // Must not crash; a lucky flip may still decode.
            _ = TunnelReply.decode(Data(bytes))
            _ = TunnelRequest.decode(Data(bytes))
            let random = (0..<Int.random(in: 0...64)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            XCTAssertNil(TunnelReply.decode(Data(random)))
        }
    }
}

final class LogTests: XCTestCase {
    func testSequenceAndOrderAcrossKinds() {
        var buffer = LogBuffer()
        XCTAssertNil(buffer.oldestSequence)
        buffer.append(.event, "a")
        buffer.append(.detail, "b")
        buffer.append(.event, "c")
        XCTAssertEqual(buffer.entries.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(buffer.entries.map(\.text), ["a", "b", "c"])
        XCTAssertEqual(buffer.lastSequence, 3)
        XCTAssertEqual(buffer.oldestSequence, 1)
    }

    func testRingsDropOldestPerKind() {
        var buffer = LogBuffer(eventCapacity: 3, detailCapacity: 5)
        buffer.append(.event, "first event")
        for index in 0..<20 { buffer.append(.detail, "detail \(index)") }
        buffer.append(.event, "second event")
        let entries = buffer.entries
        XCTAssertEqual(buffer.count, 7)
        XCTAssertEqual(entries.filter { $0.kind == .event }.map(\.text), ["first event", "second event"],
                       "details never push events out")
        XCTAssertEqual(entries.filter { $0.kind == .detail }.map(\.text), (15..<20).map { "detail \($0)" })
        XCTAssertEqual(entries.map(\.sequence), entries.map(\.sequence).sorted())
        XCTAssertEqual(buffer.oldestSequence, 1)

        for index in 0..<5 { buffer.append(.event, "event \(index)") }
        XCTAssertEqual(buffer.entries.filter { $0.kind == .event }.map(\.text), ["event 2", "event 3", "event 4"])
    }

    func testPaging() {
        var buffer = LogBuffer()
        for index in 1...25 { buffer.append(index % 3 == 0 ? .event : .detail, "line \(index)") }
        var after: UInt64 = 0
        var seen: [UInt64] = []
        var pages = 0
        while true {
            let page = buffer.entries(after: after, limit: 10)
            seen += page.entries.map(\.sequence)
            pages += 1
            after = page.entries.last?.sequence ?? after
            if !page.hasMore { break }
        }
        XCTAssertEqual(seen, Array(1...25))
        XCTAssertEqual(pages, 3)
        XCTAssertTrue(buffer.entries(after: 25, limit: 10).entries.isEmpty)
        XCTAssertFalse(buffer.entries(after: 25, limit: 10).hasMore)
        XCTAssertEqual(buffer.entries(after: 20, limit: 0).hasMore, true)
    }

    func testLongLinesAreCut() {
        var buffer = LogBuffer(maximumLineLength: 20)
        let entry = buffer.append(.detail, String(repeating: "x", count: 100))
        XCTAssertLessThanOrEqual(entry.text.utf8.count, 20)
        XCTAssertTrue(entry.text.hasSuffix("\u{2026}"))
        // Multi-byte characters are not split.
        let cut = LogBuffer.truncated(String(repeating: "\u{00E9}", count: 50), maximumBytes: 21)
        XCTAssertLessThanOrEqual(cut.utf8.count, 21)
        XCTAssertTrue(cut.unicodeScalars.dropLast().allSatisfy { $0 == "\u{00E9}" })
        XCTAssertEqual(LogBuffer.truncated("short", maximumBytes: 20), "short")
    }

    func testDefaultsBoundTheMemory() {
        let bytes = (LogBuffer.defaultEventCapacity + LogBuffer.defaultDetailCapacity)
            * (LogBuffer.defaultMaximumLineLength + MemoryLayout<LogEntry>.stride + 32)
        XCTAssertLessThan(bytes, 512 * 1024)
    }

    func testSnapshotRoundTrip() throws {
        var buffer = LogBuffer()
        buffer.append(.event, "Connecting to vpn.example.net:1194 (UDP)")
        buffer.append(.detail, "raw line")
        let snapshot = LogSnapshot(profileName: "Example", sessionStart: Date(timeIntervalSince1970: 1_700_000_000),
                                   entries: buffer.entries)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try snapshot.write(to: url)
        XCTAssertEqual(LogSnapshot.read(from: url), snapshot)

        // Overwriting replaces the file.
        let empty = LogSnapshot(profileName: "Other", sessionStart: Date(timeIntervalSince1970: 0), entries: [])
        try empty.write(to: url)
        XCTAssertEqual(LogSnapshot.read(from: url), empty)
    }

    func testDamagedSnapshotsReadAsNil() throws {
        let directory = FileManager.default.temporaryDirectory
        XCTAssertNil(LogSnapshot.read(from: directory.appendingPathComponent("missing-\(UUID().uuidString)")))

        let snapshot = LogSnapshot(profileName: "Example", sessionStart: Date(),
                                   entries: [LogEntry(sequence: 1, date: Date(), kind: .event, text: "Connected")])
        let url = directory.appendingPathComponent("snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try snapshot.write(to: url)
        let data = try Data(contentsOf: url)
        for length in stride(from: 0, to: data.count, by: 7) {
            try data.prefix(length).write(to: url)
            XCTAssertNil(LogSnapshot.read(from: url), "cut at \(length)")
        }
        try Data("not a snapshot".utf8).write(to: url)
        XCTAssertNil(LogSnapshot.read(from: url))
        try VersionedCoding.encode(snapshot, version: LogSnapshot.formatVersion + 1).write(to: url)
        XCTAssertNil(LogSnapshot.read(from: url), "a newer format")
    }
}
