// What the app and the extension know about an imported profile, apart from its text.
// The text (with private keys) lives in a SecretStore under `secretKey`, the credentials
// kept for it under `credentialsKey`.

import Foundation

/// Metadata of one imported profile.
public struct Profile: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    /// The name shown to the user.
    public var name: String
    public var serverHost: String
    public var serverPort: Int
    /// The transport as the core reports it, such as "UDP" or "TCP".
    public var transportProtocol: String
    public var added: Date
    /// A random identifier created once per profile and sent to the server as IV_HWADDR
    /// in place of the device's vendor identifier, so that two providers cannot match
    /// the device.
    public var deviceIdentifier: String
    /// What the profile needs to sign in.
    public var signIn: SignInRequirements
    /// The validity of the profile's client certificate; nil when the profile has none, it
    /// could not be read, or the profile was added before the app read it.
    public var certificateValidity: CertificateValidity?

    public init(id: UUID = UUID(),
                name: String,
                serverHost: String,
                serverPort: Int,
                transportProtocol: String,
                added: Date = Date(),
                deviceIdentifier: String = UUID().uuidString,
                signIn: SignInRequirements = .certificate,
                certificateValidity: CertificateValidity? = nil) {
        self.id = id
        self.name = name
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.transportProtocol = transportProtocol
        self.added = added
        self.deviceIdentifier = deviceIdentifier
        self.signIn = signIn
        self.certificateValidity = certificateValidity
    }

    /// The key of the profile text in a SecretStore.
    public var secretKey: String { id.uuidString }
}

// MARK: - Provider configuration

/// Why a provider configuration dictionary could not be read as a Profile.
public enum ProfileDecodingError: Error, Equatable, Sendable {
    /// A key is missing or holds a value of the wrong type or range.
    case invalidValue(key: String)
    /// Written by a newer version of the format.
    case unsupportedVersion(Int)
}

extension Profile {
    /// The version of the provider configuration format written by this code. Version 1
    /// knew certificate profiles only; version 2 writes the sign-in requirements. The
    /// certificate's validity came later as two optional keys, without a new version.
    /// Version 3 writes every date as a number, seconds since the reference date, instead
    /// of a date: tvOS saves a provider configuration that contains a date without an error
    /// but drops all of it when the configuration is loaded again (measured on tvOS 27.2).
    /// Dates of versions 1 and 2 are still read.
    public static let providerConfigurationVersion = 3

    private enum Key {
        static let version = "formatVersion"
        static let id = "id"
        static let name = "name"
        static let serverHost = "serverHost"
        static let serverPort = "serverPort"
        static let transportProtocol = "transportProtocol"
        static let added = "added"
        static let deviceIdentifier = "deviceIdentifier"
        static let signIn = "signIn"
        static let certificateNotBefore = "certificateNotBefore"
        static let certificateNotAfter = "certificateNotAfter"
    }

    /// Keys of the sign-in dictionary of version 2.
    private enum SignInKey {
        static let clientCertificate = "clientCertificate"
        static let userNameAndPassword = "userNameAndPassword"
        static let lockedUserName = "lockedUserName"
        static let embeddedCredentials = "embeddedCredentials"
        static let staticChallengeText = "staticChallengeText"
        static let staticChallengeEcho = "staticChallengeEcho"
        static let privateKeyPassword = "privateKeyPassword"
        static let allowsPasswordSave = "allowsPasswordSave"
    }

    /// The value of the sign-in key in version 1, its only one.
    private static let certificateSignInV1 = "certificate"

    /// The profile as the `providerConfiguration` of a VPN configuration, with values the
    /// system stores only (see `isStorable(providerConfiguration:)`).
    public var providerConfiguration: [String: Any] {
        var dictionary: [String: Any] = [
            Key.version: Self.providerConfigurationVersion,
            Key.id: id.uuidString,
            Key.name: name,
            Key.serverHost: serverHost,
            Key.serverPort: serverPort,
            Key.transportProtocol: transportProtocol,
            Key.added: added.timeIntervalSinceReferenceDate,
            Key.deviceIdentifier: deviceIdentifier,
            Key.signIn: Self.dictionary(of: signIn),
        ]
        if let certificateValidity {
            dictionary[Key.certificateNotBefore] = certificateValidity.notBefore.timeIntervalSinceReferenceDate
            dictionary[Key.certificateNotAfter] = certificateValidity.notAfter.timeIntervalSinceReferenceDate
        }
        return dictionary
    }

    /// The sign-in requirements as a dictionary of property-list values. Missing optional
    /// values are left out.
    private static func dictionary(of signIn: SignInRequirements) -> [String: Any] {
        var dictionary: [String: Any] = [
            SignInKey.clientCertificate: signIn.clientCertificate,
            SignInKey.userNameAndPassword: signIn.userNameAndPassword,
            SignInKey.embeddedCredentials: signIn.embeddedCredentials,
            SignInKey.privateKeyPassword: signIn.privateKeyPassword,
            SignInKey.allowsPasswordSave: signIn.allowsPasswordSave,
        ]
        if let lockedUserName = signIn.lockedUserName { dictionary[SignInKey.lockedUserName] = lockedUserName }
        if let challenge = signIn.staticChallenge {
            dictionary[SignInKey.staticChallengeText] = challenge.text
            dictionary[SignInKey.staticChallengeEcho] = challenge.echo
        }
        return dictionary
    }

    /// Whether the system stores every value of a `providerConfiguration` dictionary: strings,
    /// numbers, booleans, data, and arrays and dictionaries of these. tvOS drops the whole
    /// provider configuration when it contains anything else, such as a date, without
    /// reporting an error when it is saved.
    public static func isStorable(providerConfiguration dictionary: [String: Any]) -> Bool {
        dictionary.values.allSatisfy(isStorableValue)
    }

    private static func isStorableValue(_ value: Any) -> Bool {
        switch value {
        // NSNumber covers integers, floating-point values and booleans.
        case is String, is NSNumber, is Data: true
        case let array as [Any]: array.allSatisfy(isStorableValue)
        case let dictionary as [String: Any]: dictionary.values.allSatisfy(isStorableValue)
        default: false
        }
    }

    /// The profile id in a `providerConfiguration` dictionary, read on its own, so that a
    /// configuration that cannot be decoded as a whole (for example one of a newer format)
    /// can still be matched with its profile text. Nil if the id is missing or malformed.
    public static func identifier(inProviderConfiguration dictionary: [String: Any]) -> UUID? {
        (dictionary[Key.id] as? String).flatMap(UUID.init(uuidString:))
    }

    /// Reads a profile from a `providerConfiguration` dictionary. Throws a
    /// ProfileDecodingError on a missing key, a wrong type or a newer format version. A
    /// dictionary of version 1 reads as a certificate profile. A date is read in either form
    /// at any version: a date, as versions 1 and 2 wrote it, or a number of seconds since the
    /// reference date. The certificate's validity is optional: without both dates, or with
    /// either of the wrong type, it is unknown, so that it never keeps a profile from being
    /// read.
    public init(providerConfiguration dictionary: [String: Any]) throws {
        func value<T>(_ key: String, as type: T.Type) throws -> T {
            guard let value = dictionary[key] as? T else { throw ProfileDecodingError.invalidValue(key: key) }
            return value
        }
        func integer(_ key: String) throws -> Int {
            // NSNumber also bridges booleans and floating-point values to Int; accept
            // only whole numbers that are not booleans.
            guard let number = dictionary[key] as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID(),
                  !CFNumberIsFloatType(number) else {
                throw ProfileDecodingError.invalidValue(key: key)
            }
            return number.intValue
        }

        let version = try integer(Key.version)
        guard version >= 1 else { throw ProfileDecodingError.invalidValue(key: Key.version) }
        guard version <= Self.providerConfigurationVersion else { throw ProfileDecodingError.unsupportedVersion(version) }

        guard let id = UUID(uuidString: try value(Key.id, as: String.self)) else {
            throw ProfileDecodingError.invalidValue(key: Key.id)
        }
        let port = try integer(Key.serverPort)
        guard (0...65535).contains(port) else { throw ProfileDecodingError.invalidValue(key: Key.serverPort) }
        let signIn: SignInRequirements
        if version == 1 {
            guard try value(Key.signIn, as: String.self) == Self.certificateSignInV1 else {
                throw ProfileDecodingError.invalidValue(key: Key.signIn)
            }
            signIn = .certificate
        } else {
            signIn = try Self.signInRequirements(from: try value(Key.signIn, as: [String: Any].self))
        }
        let deviceIdentifier = try value(Key.deviceIdentifier, as: String.self)
        guard !deviceIdentifier.isEmpty else { throw ProfileDecodingError.invalidValue(key: Key.deviceIdentifier) }
        guard let added = Self.date(dictionary[Key.added]) else { throw ProfileDecodingError.invalidValue(key: Key.added) }

        self.init(id: id,
                  name: try value(Key.name, as: String.self),
                  serverHost: try value(Key.serverHost, as: String.self),
                  serverPort: port,
                  transportProtocol: try value(Key.transportProtocol, as: String.self),
                  added: added,
                  deviceIdentifier: deviceIdentifier,
                  signIn: signIn,
                  certificateValidity: Self.certificateValidity(in: dictionary))
    }

    private static func certificateValidity(in dictionary: [String: Any]) -> CertificateValidity? {
        guard let notBefore = date(dictionary[Key.certificateNotBefore]),
              let notAfter = date(dictionary[Key.certificateNotAfter]) else { return nil }
        return CertificateValidity(notBefore: notBefore, notAfter: notAfter)
    }

    /// A date in either form: a date, or a finite number of seconds since the reference
    /// date that is not a boolean. Nil for anything else.
    private static func date(_ value: Any?) -> Date? {
        if let date = value as? Date { return date }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }

    /// Reads the sign-in dictionary of version 2. A failure names the key as
    /// "signIn.<key>".
    private static func signInRequirements(from dictionary: [String: Any]) throws -> SignInRequirements {
        func invalid(_ key: String) -> ProfileDecodingError {
            .invalidValue(key: "\(Key.signIn).\(key)")
        }
        func boolean(_ key: String) throws -> Bool {
            // Accept only booleans, not numbers that bridge to them.
            guard let number = dictionary[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw invalid(key)
            }
            return number.boolValue
        }
        func optionalString(_ key: String) throws -> String? {
            guard let value = dictionary[key] else { return nil }
            guard let string = value as? String else { throw invalid(key) }
            return string
        }

        var challenge: StaticChallenge?
        if let text = try optionalString(SignInKey.staticChallengeText) {
            challenge = StaticChallenge(text: text, echo: try boolean(SignInKey.staticChallengeEcho))
        }
        return SignInRequirements(clientCertificate: try boolean(SignInKey.clientCertificate),
                                  userNameAndPassword: try boolean(SignInKey.userNameAndPassword),
                                  lockedUserName: try optionalString(SignInKey.lockedUserName),
                                  embeddedCredentials: try boolean(SignInKey.embeddedCredentials),
                                  staticChallenge: challenge,
                                  privateKeyPassword: try boolean(SignInKey.privateKeyPassword),
                                  allowsPasswordSave: try boolean(SignInKey.allowsPasswordSave))
    }
}
