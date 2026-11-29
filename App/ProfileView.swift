// The Profile screen: what is known about one profile, its button (Connect, or Cancel or
// Disconnect while the connection is about this profile), Sign-In Details, Rename and Delete
// Profile. Also the Rename screen, a single text field with the system keyboard.

import AppCore
import Shared
import SwiftUI

struct ProfileView: View {
    let profileID: UUID
    @Environment(ProfileStore.self) private var store
    @Environment(ConnectionModel.self) private var connection
    @Environment(Navigator.self) private var navigator
    @Environment(\.locale) private var locale
    @State private var isConfirmingDelete = false

    var body: some View {
        if let profile = store.profile(profileID) {
            SplitLayout(infoAlignment: .topLeading) {
                Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 8) {
                    InfoRow(LocalizedStringResource("Server", comment: "Row label: the VPN server's host name."),
                            value: profile.serverHost, identifier: "profile.server")
                    InfoRow(LocalizedStringResource("Port", comment: "Row label: the server's port and transport protocol."),
                            value: Formatting.portAndProtocol(port: profile.serverPort,
                                                              transportProtocol: profile.transportProtocol,
                                                              locale: locale),
                            identifier: "profile.port")
                    SignInRows(summary: SignInSummary(profile: profile, store: store), prefix: "profile")
                    CertificateRow(validity: profile.certificateValidity, prefix: "profile")
                    InfoRow(label: LocalizedStringResource("Added", comment: "Row label: the date the profile was added."),
                            identifier: "profile.added") {
                        Text(profile.added, format: .profileDay)
                    }
                }
            } content: {
                let action = connection.action(for: profileID)
                List {
                    Section {
                        // One button whose title follows the state of this profile, as Main's
                        // does, so that the focus stays on it. Connect opens Sign In first
                        // when the profile needs input, else returns to Main and connects.
                        // Cancel and Disconnect stay on this screen, where the button then
                        // reads Connect. While disconnecting there is no action: the button
                        // is dimmed but keeps the focus.
                        Button {
                            switch action {
                            case .connect:
                                if connection.signInPrompt(forConnecting: profileID) != nil {
                                    navigator.push(.signIn(profileID))
                                } else {
                                    navigator.popToRoot()
                                    Task { await connection.connect(profileID) }
                                }
                            case .cancel, .disconnect:
                                Task { await connection.disconnect() }
                            case nil:
                                break
                            }
                        } label: {
                            Text((action ?? .disconnect).title)
                                .foregroundStyle(action == nil ? HierarchicalShapeStyle.secondary : .primary)
                        }
                        .accessibilityIdentifier("profile.primaryAction")
                        if connection.signInDetailsPrompt(for: profileID) != nil {
                            NavigationLink(value: Route.signIn(profileID)) {
                                Text("Sign-In Details", comment: "Row on the Profile screen that opens the Sign In screen, to change the user name or passwords.")
                            }
                            .accessibilityIdentifier("profile.signInDetails")
                        }
                        NavigationLink(value: Route.rename(profileID)) {
                            Text("Rename", comment: "Row and screen title: renaming a profile.")
                        }
                        .accessibilityIdentifier("profile.rename")
                    }
                    Section {
                        Button(role: .destructive) {
                            isConfirmingDelete = true
                        } label: {
                            Text("Delete Profile", comment: "Button that removes a profile, after a confirmation.")
                        }
                        .accessibilityIdentifier("profile.delete")
                    }
                }
            }
            .navigationTitle(Text(verbatim: profile.name))
            .alert(Text("Delete “\(profile.name)”?", comment: "Title of the confirmation before deleting a profile. The placeholder is the profile's name."),
                   isPresented: $isConfirmingDelete) {
                Button(role: .destructive) {
                    navigator.pop()
                    Task {
                        do {
                            try await store.delete(profileID)
                        } catch {
                            navigator.failure = LocalizedStringResource("The profile could not be deleted.",
                                                                        comment: "Alert after deleting a profile failed.")
                        }
                    }
                } label: {
                    Text("Delete", comment: "Confirms deleting a profile.")
                }
                Button(role: .cancel) {} label: {
                    Text("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
                }
            } message: {
                if store.hasSavedPassword(profileID) {
                    Text("The profile and its saved password are removed from this Apple TV.", comment: "Message of the confirmation before deleting a profile for which a password is saved.")
                } else {
                    Text("The profile is removed from this Apple TV.", comment: "Message of the confirmation before deleting a profile.")
                }
            }
        }
    }
}

struct RenameView: View {
    let profileID: UUID
    @Environment(ProfileStore.self) private var store
    @Environment(Navigator.self) private var navigator
    @State private var name = ""
    @State private var hasLoaded = false

    var body: some View {
        Form {
            TextField(text: $name) {
                Text("Name", comment: "Label of the text field for a profile's name.")
            }
            .accessibilityIdentifier("rename.field")
            .onSubmit(save)
        }
        .navigationTitle(Text("Rename", comment: "Row and screen title: renaming a profile."))
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            name = store.profile(profileID)?.name ?? ""
        }
    }

    /// Saves the name and goes back to the profile. A blank name keeps the old one.
    private func save() {
        let newName = name
        navigator.pop()
        Task {
            do {
                try await store.rename(profileID, to: newName)
            } catch ProfileStoreError.invalidName {
                // A blank name keeps the old one; nothing to report.
            } catch {
                navigator.failure = LocalizedStringResource("The profile could not be renamed.",
                                                            comment: "Alert after renaming a profile failed.")
            }
        }
    }
}
