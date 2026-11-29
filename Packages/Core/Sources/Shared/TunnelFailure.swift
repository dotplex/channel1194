// Why a tunnel failed to start or ended by itself. The extension hands it to the system as
// an NSError; the app gets it back from the connection's last disconnect error and turns
// the reason into a sentence of its own.

import Foundation

public struct TunnelFailure: Error, Equatable, Sendable, Codable {
    /// A closed set of reasons. The raw values are stable: they travel as NSError codes
    /// between versions of the app and the extension. Never reuse or renumber them.
    public enum Reason: Int, CaseIterable, Sendable {
        /// Anything else; the detail holds the core's message.
        case other = 0
        /// The profile text is not in the secret store.
        case profileNotFound = 1
        /// The profile metadata or text cannot be read.
        case profileInvalid = 2
        /// The server's name could not be resolved.
        case serverNotResolved = 3
        /// The server did not answer in time.
        case serverTimeout = 4
        /// The server's certificate was not accepted.
        case serverCertificateRejected = 5
        /// The TLS handshake failed, for example for want of a common version or cipher.
        case tlsFailure = 6
        /// The server rejected the sign-in.
        case authenticationRejected = 7
        /// The server pushed something that cannot be set up, or the system refused the
        /// network settings.
        case unsupportedServerConfiguration = 8
        /// No network is available.
        case networkUnavailable = 9
        /// The server did not accept the client certificate (a TLS alert from the server).
        case clientCertificateRejected = 10
        /// The server ended the session (a HALT from the server).
        case serverEndedSession = 11
        /// The profile needs sign-in values (user name, password, a challenge answer, a
        /// private-key password) that the session did not get, for example on a start
        /// from outside the app.
        case credentialsRequired = 12
        /// The session was stopped before it was connected. Nothing to show.
        case cancelled = 13
        /// The server rejected the user name, password or challenge answer the session
        /// sent.
        case credentialsRejected = 14
        /// The private key could not be decrypted with the password given.
        case privateKeyPasswordRejected = 15
        /// The server asks for a sign-in step the app does not support, such as a dynamic
        /// challenge.
        case unsupportedSignIn = 16
        /// The profile's client certificate has expired, by the device's clock. Found
        /// before connecting: a server refuses such a certificate without saying so.
        case clientCertificateExpired = 17
        /// The profile's client certificate is not valid yet, by the device's clock.
        case clientCertificateNotYetValid = 18
    }

    public var reason: Reason
    /// Diagnostic text, such as the core's error label and message. Not for display as is.
    public var detail: String?

    public init(_ reason: Reason, detail: String? = nil) {
        self.reason = reason
        self.detail = detail.flatMap { $0.isEmpty ? nil : $0 }
    }

    private enum CodingKeys: String, CodingKey {
        case reason, detail
    }

    /// An unknown reason code (from a newer extension) decodes as `other`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let code = try container.decode(Int.self, forKey: .reason)
        self.init(Reason(rawValue: code) ?? .other, detail: try container.decodeIfPresent(String.self, forKey: .detail))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reason.rawValue, forKey: .reason)
        try container.encodeIfPresent(detail, forKey: .detail)
    }
}

// MARK: - NSError

extension TunnelFailure: CustomNSError {
    /// The NSError domain of tunnel failures.
    public static let errorDomain = "TunnelFailureErrorDomain"
    /// The userInfo key of the detail string.
    public static let detailKey = "TunnelFailureDetail"

    public var errorCode: Int { reason.rawValue }

    /// Property-list values only, so that the error survives the trip through the system.
    public var errorUserInfo: [String: Any] {
        guard let detail else { return [:] }
        return [Self.detailKey: detail]
    }

    /// Reads a failure back from an error of the tunnel failure domain; nil for any other
    /// error. An unknown code (from a newer extension) becomes `other`.
    public init?(error: any Error) {
        let error = error as NSError
        guard error.domain == Self.errorDomain else { return nil }
        let reason = Reason(rawValue: error.code) ?? .other
        self.init(reason, detail: error.userInfo[Self.detailKey] as? String)
    }
}
