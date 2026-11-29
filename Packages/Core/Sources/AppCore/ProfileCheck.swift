// The check of an uploaded profile before anything is stored: the app's own scan for files
// the profile refers to, then the core's reading of the profile, which also tells what the
// profile needs to sign in, the directives a connect would end on and the validity of its
// client certificate. The result is a candidate for the Review Profile screen or the reason
// for refusing the file.

import Bridge
import Foundation
import Shared

/// A profile that passed the check, as shown on the Review Profile screen.
public struct ProfileCandidate: Equatable, Sendable {
    public var name: String
    public var serverHost: String
    public var serverPort: Int
    /// "UDP" or "TCP".
    public var transportProtocol: String
    /// What the profile needs to sign in.
    public var signIn: SignInRequirements
    /// The profile text, stored in the secret store when the profile is added.
    public var text: String
    /// Credentials to store with the profile, by the rule for saving of ProfileStore. Nil
    /// from the check; the import's credentials step fills them in.
    public var credentials: StoredCredentials?
    /// The validity of the client certificate the profile uses; nil when it has none or
    /// its dates cannot be read.
    public var certificateValidity: CertificateValidity?

    public init(name: String, serverHost: String, serverPort: Int, transportProtocol: String,
                signIn: SignInRequirements = .certificate, text: String, credentials: StoredCredentials? = nil,
                certificateValidity: CertificateValidity? = nil) {
        self.name = name
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.transportProtocol = transportProtocol
        self.signIn = signIn
        self.text = text
        self.credentials = credentials
        self.certificateValidity = certificateValidity
    }
}

/// Why an uploaded file cannot be used as a profile.
public enum ProfileRefusal: Error, Equatable, Sendable {
    /// The file is not text in UTF-8.
    case notText
    /// The file holds nothing but white space.
    case empty
    /// The file is larger than `limit` bytes.
    case tooLarge(limit: Int)
    /// The profile refers to separate files, named in the order they appear.
    case refersToFiles([String])
    /// The profile has no client certificate and key of its own (external PKI).
    case needsExternalCertificate
    /// The core cannot read the profile; `message` is the core's diagnostic text.
    case unreadable(message: String)
    /// The profile has directives the core does not use and on which it would end a connect,
    /// named in the order they appear, each once; never their arguments.
    case unusableDirectives([String])
    /// The profile's client certificate expired at `expiry`.
    case certificateExpired(expiry: Date)
}

public enum ProfileCheck {
    /// The largest file accepted. A profile is a few kilobytes.
    public static let maximumSize = 256 * 1024
    /// The longest name kept, in characters.
    public static let maximumNameLength = 64
    /// The port the core uses when the profile names none.
    static let defaultPort = 1194

    /// Checks an uploaded file. `fileName` is the name it was uploaded under; `typedName` is
    /// a name the user typed; `now` is the time the certificate's validity is checked at.
    /// Runs the core's parser synchronously; it takes milliseconds.
    public static func check(_ data: Data, fileName: String? = nil, typedName: String? = nil, now: Date = Date())
        -> Result<ProfileCandidate, ProfileRefusal> {
        guard data.count <= maximumSize else { return .failure(.tooLarge(limit: maximumSize)) }
        guard !data.contains(0), var text = String(data: data, encoding: .utf8) else { return .failure(.notText) }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        return check(text: text, fileName: fileName, typedName: typedName, now: now)
    }

    /// Checks profile text that is already decoded.
    public static func check(text: String, fileName: String? = nil, typedName: String? = nil, now: Date = Date())
        -> Result<ProfileCandidate, ProfileRefusal> {
        guard text.utf8.count <= maximumSize else { return .failure(.tooLarge(limit: maximumSize)) }
        guard !text.unicodeScalars.contains("\0") else { return .failure(.notText) }
        guard !text.allSatisfy(\.isWhitespace) else { return .failure(.empty) }

        let scan = ProfileScanner.scan(text)
        if !scan.fileReferences.isEmpty { return .failure(.refersToFiles(scan.fileReferences)) }

        // The core reads the text a connect hands it, so the directives it is told to ignore
        // do not count. The profile is stored as uploaded.
        let evaluation = ProfileEvaluation.evaluate(profile: ProfileDirectives.coreText(for: text))
        if evaluation.isError { return .failure(.unreadable(message: evaluation.message)) }
        if evaluation.externalPKI { return .failure(.needsExternalCertificate) }

        let host = evaluation.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        // The core already refuses a profile without a remote; this is a second guard.
        guard !host.isEmpty else { return .failure(.unreadable(message: "no remote")) }
        let port = evaluation.remotePort.isEmpty ? defaultPort : Int(evaluation.remotePort) ?? -1
        guard (1...65535).contains(port) else {
            return .failure(.unreadable(message: "invalid port \(evaluation.remotePort)"))
        }
        if !evaluation.unusableDirectives.isEmpty { return .failure(.unusableDirectives(evaluation.unusableDirectives)) }

        // Only an expired certificate is refused. One that is not valid yet is accepted: the
        // device's clock or the time of issue may be slightly off.
        let validity = scan.usesClientCertificate ? certificateValidity(evaluation) : nil
        if let validity, validity.status(at: now) == .expired {
            return .failure(.certificateExpired(expiry: validity.notAfter))
        }

        let name = displayName(typed: typedName,
                               profileNames: [evaluation.friendlyName, evaluation.profileName],
                               fileName: fileName,
                               serverHost: host)
        return .success(ProfileCandidate(name: name, serverHost: host, serverPort: port,
                                         transportProtocol: transportName(evaluation.remoteProtocol),
                                         signIn: signInRequirements(evaluation, scan), text: text,
                                         certificateValidity: validity))
    }

    /// The validity the core's reading found for the client certificate, nil without both
    /// dates.
    static func certificateValidity(_ evaluation: ProfileEvaluation) -> CertificateValidity? {
        guard let notBefore = evaluation.certificateNotBefore, let notAfter = evaluation.certificateNotAfter else {
            return nil
        }
        return CertificateValidity(notBefore: notBefore, notAfter: notAfter)
    }

    /// What the profile needs to sign in: the core's reading, completed by the scan where
    /// the core reports nothing or something that does not apply.
    static func signInRequirements(_ evaluation: ProfileEvaluation, _ scan: ProfileScan) -> SignInRequirements {
        let userNameAndPassword = !evaluation.isAutologin
        var lockedUserName: String?
        if userNameAndPassword {
            if case .file = scan.userPass {
                // The core takes the file name of `auth-user-pass name` for a locked user
                // name; only a `setenv USERNAME` locks it then.
                lockedUserName = scan.setenvUserName
            } else {
                lockedUserName = evaluation.userLockedUsername
            }
        }
        // The core ignores a static challenge when no user name and password are asked.
        var challenge: StaticChallenge?
        if userNameAndPassword, !evaluation.staticChallenge.isEmpty {
            challenge = StaticChallenge(text: evaluation.staticChallenge, echo: evaluation.staticChallengeEcho)
        }
        // For a profile that asks for no user name and password the core always reports that
        // saving is not allowed, which then means nothing; a private-key password may still
        // be asked, and for that the profile's own setting counts.
        let allowsPasswordSave = userNameAndPassword ? evaluation.allowPasswordSave : scan.allowsPasswordSave ?? true
        return SignInRequirements(clientCertificate: scan.usesClientCertificate,
                                  userNameAndPassword: userNameAndPassword,
                                  lockedUserName: lockedUserName.flatMap { $0.isEmpty ? nil : $0 },
                                  embeddedCredentials: scan.hasEmbeddedCredentials,
                                  staticChallenge: challenge,
                                  privateKeyPassword: evaluation.privateKeyPasswordRequired,
                                  allowsPasswordSave: allowsPasswordSave)
    }

    /// "UDP" or "TCP" for the core's protocol name ("udp", "tcp-client"); UDP when empty.
    static func transportName(_ coreName: String) -> String {
        let lower = coreName.lowercased()
        if lower.isEmpty || lower.hasPrefix("udp") { return "UDP" }
        if lower.hasPrefix("tcp") { return "TCP" }
        return coreName.uppercased()
    }

    // MARK: - Names

    /// The name for a new profile: the typed name if it is not blank; else the first useful
    /// name the profile gives itself; else the file name without its extension; else the
    /// server host. A profile name equal to the server host is the core's default, not a
    /// name of the profile's own, and comes after the file name.
    public static func displayName(typed: String?, profileNames: [String], fileName: String?,
                                   serverHost: String) -> String {
        if let typed, case let name = sanitizedName(typed), !name.isEmpty { return name }
        for candidate in profileNames {
            let name = sanitizedName(candidate)
            if !name.isEmpty && name.caseInsensitiveCompare(serverHost) != .orderedSame { return name }
        }
        if let fileName {
            let base = (fileName as NSString).lastPathComponent
            let stem = (base as NSString).deletingPathExtension
            let name = sanitizedName(stem.isEmpty ? base : stem)
            if !name.isEmpty { return name }
        }
        return sanitizedName(serverHost)
    }

    /// `raw` without control and format characters, with runs of white space made a single
    /// space, trimmed and cut to `maximumNameLength` characters. Joiners inside emoji stay.
    public static func sanitizedName(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !scalars.isEmpty
                continue
            }
            let category = scalar.properties.generalCategory
            if category == .control || (category == .format && scalar != "\u{200D}") { continue }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        let name = String(scalars)
        guard name.count > maximumNameLength else { return name }
        return String(name.prefix(maximumNameLength)).trimmingCharacters(in: .whitespaces)
    }
}
