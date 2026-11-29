// The Sign-in, Password and Code rows of the Review Profile and Profile screens: how a
// profile signs in, and what the Sign In screen will ask for at connect.

import AppCore
import SwiftUI

/// The sign-in rows, inside the `Grid` of an information area. `prefix` begins their
/// accessibility identifiers, such as "review" for "review.signIn".
struct SignInRows: View {
    let summary: SignInSummary
    let prefix: String

    var body: some View {
        InfoRow(label: LocalizedStringResource("Sign-in", comment: "Row label: how the profile signs in to the server."),
                identifier: "\(prefix).signIn") {
            Text(summary.title)
        }
        if let value = summary.password.value {
            InfoRow(label: summary.passwordLabel, identifier: "\(prefix).password") {
                Text(value)
            }
        }
        if summary.asksForCodeAtEachConnect {
            InfoRow(label: LocalizedStringResource("Code", comment: "Row label: the answer to the profile's challenge, such as a code from an authenticator app."),
                    identifier: "\(prefix).code") {
                Text(SignInText.askedAtEachConnect)
            }
        }
    }
}

extension SignInSummary {
    /// The Sign-in row's value.
    var title: LocalizedStringResource {
        if credentialsInProfile {
            return usesCertificate
                ? LocalizedStringResource("Certificate, and user name and password from the profile", comment: "How a profile signs in: with its certificate, and a user name and password that stand in the profile itself.")
                : LocalizedStringResource("User name and password from the profile", comment: "How a profile signs in: with a user name and password that stand in the profile itself.")
        }
        guard asksForUserNameAndPassword else { return SignInText.certificate }
        if let userName {
            return usesCertificate
                ? LocalizedStringResource("Certificate, and user name “\(userName)”", comment: "How a profile signs in: with its certificate, and a user name and password. The placeholder is the user name.")
                : LocalizedStringResource("User name “\(userName)”", comment: "How a profile signs in: with a user name and password. The placeholder is the user name.")
        }
        return usesCertificate
            ? LocalizedStringResource("Certificate, user name and password", comment: "How a profile signs in: with its certificate, and a user name and password not entered yet.")
            : LocalizedStringResource("User name and password", comment: "How a profile signs in: with a user name and password not entered yet.")
    }

    /// The Password row's label: "Key Password" when the private key's password is the
    /// only one asked.
    var passwordLabel: LocalizedStringResource {
        if asksForPrivateKeyPassword && !asksForUserNameAndPassword {
            LocalizedStringResource("Key Password", comment: "Row label: the password that protects the profile's private key.")
        } else {
            SignInText.password
        }
    }
}

extension SignInSummary.PasswordState {
    /// The Password row's value; nil when the row is not shown.
    var value: LocalizedStringResource? {
        switch self {
        case .notAsked: nil
        case .saved: SignInText.saved
        case .askedAtEachConnect: SignInText.askedAtEachConnect
        case .notEntered:
            LocalizedStringResource("Asked when you connect", comment: "Value of the Password row: no password is saved yet, so the Sign In screen asks for it at the next connect.")
        }
    }
}

/// Texts used in more than one place, each with one comment.
enum SignInText {
    static var certificate: LocalizedStringResource {
        LocalizedStringResource("Certificate", comment: "Value of the Sign-in row: the profile signs in with the certificate inside it. Also the label of the row that shows until when that certificate is valid.")
    }

    static var password: LocalizedStringResource {
        LocalizedStringResource("Password", comment: "Row label on the Review Profile and Profile screens, and field label on the Sign In screen: the password sent with the user name.")
    }

    static var saved: LocalizedStringResource {
        LocalizedStringResource("Saved", comment: "Value of the Password row, and the placeholder of an empty password field on the Sign In screen: the password is saved on this Apple TV.")
    }

    static var askedAtEachConnect: LocalizedStringResource {
        LocalizedStringResource("Asked at each connect", comment: "Value of the Password or Code row: the Sign In screen asks for it every time, because it may not be saved.")
    }
}
