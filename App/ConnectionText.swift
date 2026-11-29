// The words and symbols for the connection's state, the main button and the reasons for a
// failure. The state is always told by symbol and text together, never by colour.

import AppCore
import Shared
import SwiftUI

extension ConnectionState {
    var title: LocalizedStringResource {
        switch self {
        case .notConnected: LocalizedStringResource("Not Connected", comment: "Connection status.")
        case .connecting: LocalizedStringResource("Connecting…", comment: "Connection status.")
        case .connected: LocalizedStringResource("Connected", comment: "Connection status.")
        case .reconnecting: LocalizedStringResource("Reconnecting…", comment: "Connection status.")
        case .disconnecting: LocalizedStringResource("Disconnecting…", comment: "Connection status.")
        }
    }

    /// The SF Symbol of the status area. `failed` marks a not-connected state after a failure.
    func symbolName(failed: Bool) -> String {
        switch self {
        case .notConnected: failed ? "exclamationmark.shield" : "shield.slash"
        case .connecting, .reconnecting, .disconnecting: "shield.lefthalf.filled"
        case .connected: "checkmark.shield.fill"
        }
    }

    /// The state is on its way somewhere: the symbol pulses.
    var isTransient: Bool {
        switch self {
        case .connecting, .reconnecting, .disconnecting: true
        case .notConnected, .connected: false
        }
    }
}

extension ConnectingStep {
    var title: LocalizedStringResource {
        switch self {
        case .preparing:
            LocalizedStringResource("Preparing", comment: "The step shown below “Connecting…”.")
        case .resolving:
            LocalizedStringResource("Resolving Server", comment: "The step shown below “Connecting…”: looking up the server's address.")
        case .contacting:
            LocalizedStringResource("Contacting Server", comment: "The step shown below “Connecting…”.")
        case .authenticating:
            LocalizedStringResource("Authenticating", comment: "The step shown below “Connecting…”.")
        }
    }
}

extension ConnectionAction {
    var title: LocalizedStringResource {
        switch self {
        case .connect: LocalizedStringResource("Connect", comment: "Button that starts the VPN connection.")
        case .cancel: LocalizedStringResource("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
        case .disconnect: LocalizedStringResource("Disconnect", comment: "Button that ends the VPN connection.")
        }
    }
}

extension TunnelFailure.Reason {
    /// One plain sentence for the status area.
    var sentence: LocalizedStringResource {
        switch self {
        case .other:
            LocalizedStringResource("The connection could not be established.", comment: "Reason for a failed connection.")
        case .profileNotFound:
            LocalizedStringResource("The profile is missing on this Apple TV. Add it again.", comment: "Reason for a failed connection.")
        case .profileInvalid:
            LocalizedStringResource("The profile could not be read. Add it again.", comment: "Reason for a failed connection.")
        case .serverNotResolved:
            LocalizedStringResource("The server's name could not be found.", comment: "Reason for a failed connection: DNS lookup of the server failed.")
        case .serverTimeout:
            LocalizedStringResource("The server did not answer.", comment: "Reason for a failed connection.")
        case .serverCertificateRejected:
            LocalizedStringResource("The server's certificate was not accepted.", comment: "Reason for a failed connection.")
        case .tlsFailure:
            LocalizedStringResource("A secure connection to the server could not be set up.", comment: "Reason for a failed connection: the TLS handshake failed.")
        case .authenticationRejected:
            LocalizedStringResource("The server rejected the sign-in.", comment: "Reason for a failed connection. Covers certificates as well as user names and passwords.")
        case .unsupportedServerConfiguration:
            LocalizedStringResource("The server's settings cannot be used on this Apple TV.", comment: "Reason for a failed connection.")
        case .networkUnavailable:
            LocalizedStringResource("This Apple TV is not connected to a network.", comment: "Reason for a failed connection.")
        case .clientCertificateRejected:
            LocalizedStringResource("The server did not accept the profile's certificate.", comment: "Reason for a failed connection.")
        case .serverEndedSession:
            LocalizedStringResource("The server ended the connection.", comment: "Reason for a lost connection.")
        case .credentialsRequired:
            LocalizedStringResource("Sign-in details are missing. Select Connect to enter them.", comment: "Reason for a failed connection: the profile needs a user name, password, code or private-key password that the connection did not get, for example when it was started from tvOS Settings.")
        case .cancelled:
            LocalizedStringResource("The connection was stopped.", comment: "Reason for an ended connection. Normally not shown.")
        case .credentialsRejected:
            Self.credentialsRejectedSentence(withCode: false)
        case .privateKeyPasswordRejected:
            Self.privateKeyPasswordRejectedSentence
        case .unsupportedSignIn:
            LocalizedStringResource("The server asks for a sign-in step that this app does not support.", comment: "Reason for a failed connection, for example a dynamic challenge.")
        case .clientCertificateExpired:
            LocalizedStringResource("The profile's certificate has expired. Add a new profile.", comment: "Reason for a failed connection: the profile's client certificate has expired, by this Apple TV's clock. Shown when the expiry date is not at hand.")
        case .clientCertificateNotYetValid:
            LocalizedStringResource("The profile's certificate is not valid yet.", comment: "Reason for a failed connection: the profile's client certificate is not valid yet, by this Apple TV's clock. Shown when the date is not at hand.")
        }
    }

    /// The sentence for the status area when the failure is about `profile`: a profile with
    /// a code names the code among what the server may have rejected; a certificate's
    /// failure names its date; a timeout of a profile with a client certificate names the
    /// certificate as a possible cause, since a server refuses one without saying so.
    func sentence(for profile: Profile?) -> LocalizedStringResource {
        switch self {
        case .credentialsRejected where profile?.signIn.asksForCode == true:
            return Self.credentialsRejectedSentence(withCode: true)
        case .clientCertificateExpired:
            guard let date = profile?.certificateValidity?.notAfter else { return sentence }
            return LocalizedStringResource("The profile's certificate expired on \(date, format: .profileDay). Add a new profile.", comment: "Reason for a failed connection: the profile's client certificate has expired, by this Apple TV's clock. The placeholder is the expiry date, such as “22 February 2027”.")
        case .clientCertificateNotYetValid:
            guard let date = profile?.certificateValidity?.notBefore else { return sentence }
            return LocalizedStringResource("The profile's certificate is not valid before \(date, format: .profileDay).", comment: "Reason for a failed connection: the profile's client certificate is not valid yet, by this Apple TV's clock. The placeholder is the date it becomes valid, such as “3 March 2027”.")
        case .serverTimeout where profile?.signIn.clientCertificate == true:
            return LocalizedStringResource("The server did not answer. It may be unreachable, or it may not accept the profile's certificate.", comment: "Reason for a failed connection of a profile with a client certificate. A server that refuses the certificate does not answer at all, so the app cannot tell the two causes apart.")
        default:
            return sentence
        }
    }

    /// The server rejected what was sent for signing in; `withCode` for a profile that also
    /// sends the answer to a static challenge. Also the reason line of the Sign In screen.
    static func credentialsRejectedSentence(withCode: Bool) -> LocalizedStringResource {
        if withCode {
            LocalizedStringResource("The server rejected the user name, password or code.", comment: "Reason for a failed connection, also shown on the Sign In screen, for a profile that asks for a code with the password.")
        } else {
            LocalizedStringResource("The server rejected the user name or password.", comment: "Reason for a failed connection, also shown on the Sign In screen.")
        }
    }

    /// The private key could not be decrypted. Also the reason line of the Sign In screen.
    static var privateKeyPasswordRejectedSentence: LocalizedStringResource {
        LocalizedStringResource("The password for the private key is wrong.", comment: "Reason for a failed connection, also shown on the Sign In screen.")
    }
}

extension SignInRequirements {
    /// A code, the answer to a static challenge, is asked with the password at each connect.
    var asksForCode: Bool {
        userNameAndPassword && staticChallenge != nil
    }
}
