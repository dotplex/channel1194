// Signing in: what a profile needs, the credentials kept for it on the device, and the
// values the app hands the extension for one connect. Passwords never appear in the
// description of these values, so that a stray log line cannot leak one.

import Foundation

// MARK: - Requirements

/// A static challenge of the profile: a question asked together with the password.
public struct StaticChallenge: Codable, Sendable, Equatable {
    /// The text to show the user.
    public var text: String
    /// The answer may be shown while it is typed.
    public var echo: Bool

    public init(text: String, echo: Bool) {
        self.text = text
        self.echo = echo
    }
}

/// What a profile needs to sign in to the server.
public struct SignInRequirements: Codable, Sendable, Equatable {
    /// The profile carries a client certificate and key and uses them.
    public var clientCertificate: Bool
    /// A user name and password are asked for (the core's "not autologin").
    public var userNameAndPassword: Bool
    /// The user name the profile fixes, if any; then only the password is asked.
    public var lockedUserName: String?
    /// User name and password stand in the profile itself; nothing is asked.
    public var embeddedCredentials: Bool
    /// A static challenge, asked together with the password.
    public var staticChallenge: StaticChallenge?
    /// The private key is protected by a password.
    public var privateKeyPassword: Bool
    /// The profile allows saving passwords on the device.
    public var allowsPasswordSave: Bool

    public init(clientCertificate: Bool = false,
                userNameAndPassword: Bool = false,
                lockedUserName: String? = nil,
                embeddedCredentials: Bool = false,
                staticChallenge: StaticChallenge? = nil,
                privateKeyPassword: Bool = false,
                allowsPasswordSave: Bool = true) {
        self.clientCertificate = clientCertificate
        self.userNameAndPassword = userNameAndPassword
        self.lockedUserName = lockedUserName
        self.embeddedCredentials = embeddedCredentials
        self.staticChallenge = staticChallenge
        self.privateKeyPassword = privateKeyPassword
        self.allowsPasswordSave = allowsPasswordSave
    }

    /// A client certificate and key, and nothing to ask.
    public static let certificate = SignInRequirements(clientCertificate: true)

    /// Something is asked before a connect: a user name and password, a static challenge
    /// or a private-key password.
    public var asksForAnything: Bool {
        userNameAndPassword || staticChallenge != nil || privateKeyPassword
    }

    /// A password of either kind is asked: the sign-in password or the private key's.
    public var asksForPassword: Bool {
        userNameAndPassword || privateKeyPassword
    }

    /// A password is asked and the profile allows saving it on the device.
    public var canSavePasswords: Bool {
        asksForPassword && allowsPasswordSave
    }

    /// The user is asked at every connect: for the answer to a static challenge, which is
    /// never saved, or for a password the profile does not allow to be saved.
    public var needsInputAtEveryConnect: Bool {
        staticChallenge != nil || (asksForPassword && !allowsPasswordSave)
    }
}

// MARK: - Stored credentials

/// The credentials kept for one profile in the secret store, under the profile's
/// `credentialsKey`. The answer to a static challenge is never among them.
public struct StoredCredentials: Codable, Sendable, Equatable {
    /// The version of the stored format written by this code.
    public static let formatVersion = 1

    public var userName: String?
    public var password: String?
    public var privateKeyPassword: String?

    public init(userName: String? = nil, password: String? = nil, privateKeyPassword: String? = nil) {
        self.userName = userName
        self.password = password
        self.privateKeyPassword = privateKeyPassword
    }

    /// Nothing worth keeping: every value is missing or empty.
    public var isEmpty: Bool {
        [userName, password, privateKeyPassword].allSatisfy { $0?.isEmpty ?? true }
    }

    /// A password of either kind is present and not empty.
    public var hasPassword: Bool {
        !(password?.isEmpty ?? true) || !(privateKeyPassword?.isEmpty ?? true)
    }

    /// The credentials as stored data.
    public func encoded() throws -> Data {
        try VersionedCoding.encode(self, version: Self.formatVersion)
    }

    /// Reads stored credentials; nil if `data` is damaged or of another version.
    public static func decode(_ data: Data) -> StoredCredentials? {
        VersionedCoding.decode(StoredCredentials.self, from: data, version: formatVersion)
    }
}

extension Profile {
    /// The suffix that follows the profile id in the key of its stored credentials.
    public static let credentialsKeySuffix = ".credentials"

    /// The key of the profile's stored credentials in a SecretStore.
    public var credentialsKey: String { id.uuidString + Self.credentialsKeySuffix }

    /// The profile id in a key of stored credentials; nil for any other key.
    public static func identifier(inCredentialsKey key: String) -> UUID? {
        guard key.hasSuffix(credentialsKeySuffix) else { return nil }
        return UUID(uuidString: String(key.dropLast(credentialsKeySuffix.count)))
    }
}

// MARK: - Values for one connect

/// The sign-in values the app hands the extension for one connect, as start options of the
/// tunnel. Values that are missing are not sent; empty strings are sent as they are.
public struct SessionSignIn: Sendable, Equatable {
    public var userName: String?
    public var password: String?
    public var staticChallengeResponse: String?
    public var privateKeyPassword: String?

    private enum Key {
        static let userName = "signIn.userName"
        static let password = "signIn.password"
        static let staticChallengeResponse = "signIn.staticChallengeResponse"
        static let privateKeyPassword = "signIn.privateKeyPassword"
    }

    public init(userName: String? = nil, password: String? = nil, staticChallengeResponse: String? = nil,
                privateKeyPassword: String? = nil) {
        self.userName = userName
        self.password = password
        self.staticChallengeResponse = staticChallengeResponse
        self.privateKeyPassword = privateKeyPassword
    }

    /// The values as start options of the tunnel, strings only.
    public var startOptions: [String: NSObject] {
        var options: [String: NSObject] = [:]
        options[Key.userName] = userName.map { $0 as NSString }
        options[Key.password] = password.map { $0 as NSString }
        options[Key.staticChallengeResponse] = staticChallengeResponse.map { $0 as NSString }
        options[Key.privateKeyPassword] = privateKeyPassword.map { $0 as NSString }
        return options
    }

    /// Reads the values from the start options of the tunnel. Nil when there are no options
    /// or none of them is a sign-in value; other options are ignored.
    public init?(startOptions: [String: NSObject]?) {
        guard let startOptions else { return nil }
        func string(_ key: String) -> String? {
            (startOptions[key] as? NSString).map { String($0) }
        }
        self.init(userName: string(Key.userName),
                  password: string(Key.password),
                  staticChallengeResponse: string(Key.staticChallengeResponse),
                  privateKeyPassword: string(Key.privateKeyPassword))
        if userName == nil && password == nil && staticChallengeResponse == nil && privateKeyPassword == nil {
            return nil
        }
    }
}

// MARK: - Redacted descriptions

/// "set" or "none" in place of a value that must not be shown.
private func presence(_ value: String?) -> String {
    value == nil ? "none" : "set"
}

extension StoredCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "StoredCredentials(userName: \(presence(userName)), password: \(presence(password)), "
            + "privateKeyPassword: \(presence(privateKeyPassword)))"
    }

    public var debugDescription: String { description }

    /// No children, so that dump() and the debugger show the description only.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension SessionSignIn: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "SessionSignIn(userName: \(presence(userName)), password: \(presence(password)), "
            + "staticChallengeResponse: \(presence(staticChallengeResponse)), "
            + "privateKeyPassword: \(presence(privateKeyPassword)))"
    }

    public var debugDescription: String { description }

    /// No children, so that dump() and the debugger show the description only.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
