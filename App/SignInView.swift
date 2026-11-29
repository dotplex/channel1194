// The Sign In screen: the fields a profile asks for, Save Password and Connect. It opens from
// Connect when the profile needs input, and from Sign-In Details on the Profile screen. The
// prompt is taken once, when the screen opens, so that the screen does not change under the
// user. Connect with a needed field empty only moves the focus there; otherwise it stores
// and connects by ConnectionModel's rules and returns to Main. Back leaves without
// connecting and without storing anything.

import AppCore
import Shared
import SwiftUI

struct SignInView: View {
    let profileID: UUID
    @Environment(ConnectionModel.self) private var connection

    var body: some View {
        // The form keeps the prompt it was first given; later prompts are ignored.
        if let prompt = connection.signInDetailsPrompt(for: profileID) {
            SignInForm(prompt: prompt)
        }
    }
}

private struct SignInForm: View {
    @Environment(ConnectionModel.self) private var connection
    @Environment(Navigator.self) private var navigator
    @State private var prompt: SignInPrompt
    @State private var userName: String
    @State private var password = ""
    @State private var code = ""
    @State private var keyPassword = ""
    @State private var savePassword: Bool
    @FocusState private var focus: Focus?

    private enum Focus: Hashable {
        case field(SignInField)
        case connect
    }

    init(prompt: SignInPrompt) {
        _prompt = State(initialValue: prompt)
        let entry = prompt.initialEntry
        _userName = State(initialValue: entry.userName ?? "")
        _savePassword = State(initialValue: entry.savePassword)
    }

    private var entry: SignInEntry {
        SignInEntry(userName: userName, password: password, staticChallengeResponse: code,
                    privateKeyPassword: keyPassword, savePassword: savePassword)
    }

    /// The first field, in the screen's order, that still needs a value.
    private var firstMissingField: SignInField? {
        let missing = prompt.missingFields(in: entry)
        return SignInField.allCases.first { missing.contains($0) }
    }

    var body: some View {
        Form {
            if let reason = prompt.reason {
                // A sentence above the fields, not a row: it cannot be selected.
                Section {} header: {
                    Text(reason.sentence(withCode: prompt.staticChallenge != nil))
                        .textCase(nil)
                        .accessibilityIdentifier("signIn.reason")
                }
            }
            switch prompt.userName {
            case .none:
                EmptyView()
            case .editable:
                Section {
                    TextField(text: $userName) { Text(Self.userNameLabel) }
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focus, equals: .field(.userName))
                        .accessibilityIdentifier("signIn.userName")
                } header: {
                    Header(Self.userNameLabel)
                }
            case .fixed(let name):
                Section {
                    Text(verbatim: name)
                        .accessibilityIdentifier("signIn.fixedUserName")
                } header: {
                    Header(Self.userNameLabel)
                }
            }
            if let field = prompt.password {
                Section {
                    SecureField(text: $password, prompt: field.isSaved ? Text(SignInText.saved) : nil) {
                        Text(SignInText.password)
                    }
                    .focused($focus, equals: .field(.password))
                    .accessibilityIdentifier("signIn.password")
                } header: {
                    Header(SignInText.password)
                }
            }
            if let challenge = prompt.staticChallenge {
                Section {
                    Group {
                        if challenge.echo {
                            TextField(text: $code) { Text(verbatim: challenge.text) }
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField(text: $code) { Text(verbatim: challenge.text) }
                        }
                    }
                    .focused($focus, equals: .field(.staticChallengeResponse))
                    .accessibilityIdentifier("signIn.code")
                } header: {
                    Text(verbatim: challenge.text)
                        .textCase(nil)
                }
            }
            if let field = prompt.privateKeyPassword {
                Section {
                    SecureField(text: $keyPassword, prompt: field.isSaved ? Text(SignInText.saved) : nil) {
                        Text(Self.keyPasswordLabel)
                    }
                    .focused($focus, equals: .field(.privateKeyPassword))
                    .accessibilityIdentifier("signIn.keyPassword")
                } header: {
                    Header(Self.keyPasswordLabel)
                }
            }
            Section {
                if prompt.showsSavePassword {
                    Toggle(isOn: $savePassword) {
                        Text("Save Password", comment: "Switch on the Sign In screen: keep the passwords on this Apple TV for the next connect.")
                    }
                    .accessibilityIdentifier("signIn.savePassword")
                }
                Button(action: connect) {
                    Text(ConnectionAction.connect.title)
                }
                .focused($focus, equals: .connect)
                .accessibilityIdentifier("signIn.connect")
            }
        }
        .defaultFocus($focus, initialFocus)
        .navigationTitle(Text("Sign In to “\(prompt.profileName)”",
                              comment: "Title of the screen that asks for the sign-in details of a profile. The placeholder is the profile's name."))
    }

    /// Where the focus starts: on the first field that needs a value, else on Connect. Taken
    /// from the entry the screen starts with.
    private var initialFocus: Focus {
        let missing = prompt.missingFields(in: prompt.initialEntry)
        return SignInField.allCases.first { missing.contains($0) }.map(Focus.field) ?? .connect
    }

    private func connect() {
        if let field = firstMissingField {
            focus = .field(field)
            return
        }
        let id = prompt.profileID
        let entry = entry
        navigator.popToRoot(focusing: .primaryAction)
        Task { await connection.connect(id, entry: entry) }
    }

    private static var userNameLabel: LocalizedStringResource {
        LocalizedStringResource("User Name", comment: "Field label on the Sign In screen.")
    }

    private static var keyPasswordLabel: LocalizedStringResource {
        LocalizedStringResource("Private Key Password", comment: "Field label on the Sign In screen: the password that protects the profile's private key.")
    }
}

/// A field's label above it, as written, not in the capitals of a section header: it names
/// the field, as the challenge's text does in its own case.
private struct Header: View {
    let text: LocalizedStringResource

    init(_ text: LocalizedStringResource) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .textCase(nil)
    }
}

extension SignInPrompt.Reason {
    /// The line above the fields; `withCode` for a profile that asks for a code.
    func sentence(withCode: Bool) -> LocalizedStringResource {
        switch self {
        case .credentialsRejected: TunnelFailure.Reason.credentialsRejectedSentence(withCode: withCode)
        case .privateKeyPasswordRejected: TunnelFailure.Reason.privateKeyPasswordRejectedSentence
        }
    }
}
