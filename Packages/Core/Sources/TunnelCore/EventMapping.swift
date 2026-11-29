// What the core's events, error labels and log lines mean for the status, the log and
// failures. Event names come from openvpn/client/clievent.hpp, error labels from
// openvpn/error/error.hpp.

import Foundation
import Shared

/// One event of the core, as a plain value.
public struct CoreEvent: Equatable, Sendable {
    public var name: String
    public var info: String
    public var isError: Bool
    public var isFatal: Bool

    public init(name: String, info: String = "", isError: Bool = false, isFatal: Bool = false) {
        self.name = name
        self.info = info
        self.isError = isError
        self.isFatal = isFatal
    }
}

/// What the engine knows about the session when it classifies a failure.
struct FailureContext: Equatable, Sendable {
    /// The last transport error was a failure to resolve the server's name, and no
    /// connection attempt has started since.
    var resolveFailed = false
    /// The core reported any progress event (resolving, contacting, ...).
    var madeProgress = false
    /// The network path is usable, as far as the engine knows.
    var networkUsable = true
    /// The session sent a user name and password (and the answer to a static challenge,
    /// if the profile has one).
    var sentCredentials = false
}

enum EventMapping {
    /// The connect step an event moves to, or nil if it does not change the step.
    static func step(for name: String) -> TunnelStatus.ConnectStep? {
        switch name {
        case "RESOLVE": return .resolving
        case "WAIT", "WAIT_PROXY", "CONNECTING": return .contacting
        case "AUTH_PENDING", "GET_CONFIG", "ASSIGN_IP", "ADD_ROUTES": return .authenticating
        case "CONNECTED": return .connected
        // After a resume the core starts a new connection attempt.
        case "RECONNECTING", "RESUME": return .reconnecting
        case "PAUSE": return .paused
        case "DISCONNECTED": return .disconnected
        default: return nil
        }
    }

    /// Whether the event counts as progress of the connection, for failure classification.
    static func isProgress(_ name: String) -> Bool {
        switch name {
        case "RESOLVE", "WAIT", "WAIT_PROXY", "CONNECTING", "AUTH_PENDING", "GET_CONFIG", "ASSIGN_IP", "ADD_ROUTES",
             "CONNECTED", "RECONNECTING":
            return true
        default:
            return false
        }
    }

    /// A short readable log line for the event, or nil if it gets none. The line of a
    /// fatal event follows its failure in `context`. No line holds anything the user typed.
    static func logLine(for event: CoreEvent, context: FailureContext = FailureContext()) -> String? {
        switch event.name {
        case "RESOLVE": return "Resolving server address"
        case "WAIT": return "Contacting the server"
        case "WAIT_PROXY": return "Contacting the proxy"
        case "AUTH_PENDING": return "Waiting for the server to approve the sign-in"
        case "GET_CONFIG": return "Getting the configuration"
        case "CONNECTED": return "Connected"
        case "RECONNECTING": return "Reconnecting"
        case "PAUSE": return event.info.isEmpty ? "Paused" : "Paused (\(event.info))"
        case "RESUME": return "Resuming"
        case "DISCONNECTED": return "Disconnected"
        case "COMPRESSION_ENABLED": return "Compression enabled"
        case "TRANSPORT_ERROR":
            return isResolveError(event.info) ? "Server name could not be resolved" : "Connection error"
        case "TUN_ERROR": return "Tunnel error"
        case "CLIENT_RESTART": return "The server asked to reconnect"
        default:
            guard event.isFatal else { return nil }
            if event.name == "AUTH_FAILED" && isNoSharedCipher(event.info) {
                return "No data-channel cipher in common with the server"
            }
            switch failure(forFatal: event, context: context).reason {
            case .authenticationRejected: return "Sign-in rejected by the server"
            case .credentialsRejected: return "User name, password or challenge answer rejected by the server"
            case .privateKeyPasswordRejected: return "The private key password was not accepted"
            case .unsupportedSignIn: return "The server asks for a sign-in step that is not supported"
            case .serverCertificateRejected: return "Server certificate not accepted"
            case .clientCertificateRejected: return "Client certificate rejected by the server"
            case .tlsFailure: return "TLS handshake failed"
            case .serverTimeout: return "No answer from the server"
            case .serverEndedSession: return "The server ended the session"
            case .credentialsRequired: return "The server asks for credentials"
            case .unsupportedServerConfiguration: return "The tunnel could not be set up"
            default: return "Error \(event.name)"
            }
        }
    }

    /// The text of an AUTH_FAILED from a server that shares no data-channel cipher with the
    /// client. OpenVPN 2.6 servers send "AUTH_FAILED,Data channel cipher negotiation failed
    /// (no shared cipher)"; the core passes on the text after the comma as the event's info.
    static func isNoSharedCipher(_ info: String) -> Bool {
        info.range(of: "no shared cipher", options: .caseInsensitive) != nil
            || info.range(of: "cipher negotiation failed", options: .caseInsensitive) != nil
    }

    /// A session end caused by a private key that could not be decrypted: OpenSSL's "bad
    /// decrypt" or "bad password read" for the key, in the message of the core's PKey
    /// parser ("PKey::parse_pem: error in private key: ..."). The core labels it
    /// PEM_PASSWORD_FAIL for a traditional PEM key but leaves the label empty for an
    /// encrypted PKCS #8 key, whose error comes from another part of OpenSSL.
    static func isPrivateKeyDecryptError(_ message: String) -> Bool {
        guard message.range(of: "error in private key", options: .caseInsensitive) != nil else { return false }
        return message.range(of: "bad decrypt", options: .caseInsensitive) != nil
            || message.range(of: "bad password read", options: .caseInsensitive) != nil
    }

    /// A transport error caused by a failed name lookup (see the transports in
    /// openvpn/transport/client/, "DNS resolve error on ...").
    static func isResolveError(_ info: String) -> Bool {
        info.range(of: "resolve error", options: .caseInsensitive) != nil
    }

    /// The failure reason for an event name or error label, or nil if there is none in
    /// particular.
    static func failureReason(forName name: String) -> TunnelFailure.Reason? {
        switch name {
        case "AUTH_FAILED", "SESSION_EXPIRED":
            return .authenticationRejected
        case "CERT_VERIFY_FAIL":
            return .serverCertificateRejected
        case "TLS_VERSION_MIN", "TLS_ALERT_PROTOCOL_VERSION", "TLS_ALERT_HANDSHAKE_FAILURE", "TLS_ALERT_MISC",
             "TLS_SIGALG_DISALLOWED_OR_UNSUPPORTED", "SSL_CA_MD_TOO_WEAK", "SSL_CA_KEY_TOO_SMALL", "SSL_DH_KEY_TOO_SMALL",
             "SSL_ERROR":
            return .tlsFailure
        // Alerts sent by the server about the client's certificate.
        case "TLS_ALERT_UNKNOWN_CA", "TLS_ALERT_BAD_CERTIFICATE", "TLS_ALERT_CERTIFICATE_EXPIRED",
             "TLS_ALERT_CERTIFICATE_REVOKED", "TLS_ALERT_UNSUPPORTED_CERTIFICATE", "TLS_ALERT_CERTIFICATE_REQUIRED":
            return .clientCertificateRejected
        case "CONNECTION_TIMEOUT", "HANDSHAKE_TIMEOUT":
            return .serverTimeout
        case "NETWORK_UNAVAILABLE":
            return .networkUnavailable
        case "RESOLVE_ERROR":
            return .serverNotResolved
        case "TUN_SETUP_FAILED", "TUN_IFACE_CREATE", "TUN_IFACE_DISABLED", "TUN_HALT", "TAP_NOT_SUPPORTED":
            return .unsupportedServerConfiguration
        case "NEED_CREDS":
            return .credentialsRequired
        case "DYNAMIC_CHALLENGE", "PROXY_NEED_CREDS":
            return .unsupportedSignIn
        case "CLIENT_HALT":
            return .serverEndedSession
        case "PEM_PASSWORD_FAIL":
            return .privateKeyPasswordRejected
        default:
            return nil
        }
    }

    /// The failure for a fatal event. An AUTH_FAILED is a rejected password when the
    /// session sent one, and no sign-in matter at all when the server shares no cipher.
    static func failure(forFatal event: CoreEvent, context: FailureContext) -> TunnelFailure {
        let detail = event.info.isEmpty ? event.name : "\(event.name): \(event.info)"
        var reason = failureReason(forName: event.name) ?? .other
        if reason == .serverTimeout {
            reason = refinedTimeout(context)
        }
        if event.name == "AUTH_FAILED" {
            if isNoSharedCipher(event.info) {
                reason = .unsupportedServerConfiguration
            } else if context.sentCredentials {
                reason = .credentialsRejected
            }
        }
        return TunnelFailure(reason, detail: detail)
    }

    /// The failure for a session that ended with an error and no failure recorded before.
    /// A session that ends with an error before any progress was refused by the core's
    /// reading of the profile.
    static func failure(forSessionEndLabel label: String, message: String, context: FailureContext) -> TunnelFailure {
        let detail = [label, message].filter { !$0.isEmpty }.joined(separator: ": ")
        if var reason = failureReason(forName: label) {
            if reason == .serverTimeout { reason = refinedTimeout(context) }
            return TunnelFailure(reason, detail: detail)
        }
        if isPrivateKeyDecryptError(message) {
            return TunnelFailure(.privateKeyPasswordRejected, detail: detail)
        }
        if !context.madeProgress && label.isEmpty {
            return TunnelFailure(.profileInvalid, detail: detail)
        }
        return TunnelFailure(.other, detail: detail)
    }

    /// The failure when the first connect does not succeed in time, classified like the
    /// core's CONNECTION_TIMEOUT.
    static func timeoutFailure(context: FailureContext, seconds: TimeInterval) -> TunnelFailure {
        TunnelFailure(refinedTimeout(context), detail: "no connection after \(Int(seconds)) s")
    }

    /// The readable log line for a timeout reason.
    static func logLine(for reason: TunnelFailure.Reason) -> String? {
        switch reason {
        case .networkUnavailable: return "No network"
        case .serverNotResolved: return "Server name could not be resolved"
        case .serverTimeout: return "No answer from the server"
        default: return nil
        }
    }

    /// The readable log line for a session that ended with an error and no event to say
    /// why, or nil if it gets none.
    static func logLine(forSessionEnd reason: TunnelFailure.Reason) -> String? {
        switch reason {
        case .privateKeyPasswordRejected: return "The private key password was not accepted"
        default: return nil
        }
    }

    /// A timeout after failed name lookups means the name could not be resolved; without
    /// a network it means no network.
    private static func refinedTimeout(_ context: FailureContext) -> TunnelFailure.Reason {
        if !context.networkUsable { return .networkUnavailable }
        if context.resolveFailed { return .serverNotResolved }
        return .serverTimeout
    }

    /// "TLS 1.3, TLS_AES_256_GCM_SHA384" from the core's handshake log line, which ends in
    /// ", cipher: " and OpenSSL's cipher description (name, then version, then details).
    static func handshakeSummary(fromLog line: String) -> String? {
        guard line.contains("Handshake"), let range = line.range(of: "cipher: ") else { return nil }
        let words = line[range.upperBound...].split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        let cipher = String(words[0])
        var version = String(words[1])
        if version.hasPrefix("TLSv") {
            version = "TLS " + version.dropFirst(4)
        }
        return "\(version), \(cipher)"
    }
}
