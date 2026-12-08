// Review Profile: a received or downloaded profile before it is stored. It is a state of the
// screen the profile came to, not a screen of its own, so the profile never travels through
// the navigation. The screen that shows it decides what Cancel and Back do and how the
// profile is stored; Add Profile returns to Main.

import AppCore
import Shared
import SwiftUI

struct ReviewProfileContent: View {
    let candidate: ProfileCandidate
    /// The page on the phone or computer may still send the sign-in details.
    var showsSignInHint = false
    /// Storing the profile failed the last time.
    var addFailed = false
    /// Stores the profile; nil when nothing was stored.
    let add: () async -> Profile?
    let cancel: () -> Void
    @Environment(ProfileStore.self) private var store
    @Environment(Navigator.self) private var navigator
    @Environment(\.locale) private var locale

    var body: some View {
        SplitLayout(infoAlignment: .topLeading) {
            VStack(alignment: .leading, spacing: 40) {
                Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 8) {
                    InfoRow(LocalizedStringResource("Server", comment: "Row label: the VPN server's host name."),
                            value: candidate.serverHost, identifier: "review.server")
                    InfoRow(LocalizedStringResource("Port", comment: "Row label: the server's port and transport protocol."),
                            value: Formatting.portAndProtocol(port: candidate.serverPort,
                                                              transportProtocol: candidate.transportProtocol,
                                                              locale: locale),
                            identifier: "review.port")
                    SignInRows(summary: SignInSummary(candidate: candidate), prefix: "review")
                    CertificateRow(validity: candidate.certificateValidity, prefix: "review")
                }
                if showsSignInHint {
                    Text("Enter the sign-in details on your iPhone or computer now, or later on this Apple TV.",
                         comment: "Review Profile screen, below the rows, while the page on the phone or computer may still send the user name and passwords.")
                        .accessibilityIdentifier("review.signInHint")
                }
                if addFailed {
                    Text("The profile could not be added to this Apple TV.",
                         comment: "Review Profile screen: storing the profile failed, for example because adding VPN configurations was not allowed.")
                        .accessibilityIdentifier("review.failure")
                }
            }
        } content: {
            List {
                Section {
                    Button {
                        Task {
                            guard let profile = await add() else { return }
                            // Main puts the focus on the new profile's row. When it is the
                            // only profile, on the main button instead, which connects it in
                            // one press.
                            let isOnlyProfile = store.profiles.map(\.id) == [profile.id]
                            navigator.popToRoot(focusing: isOnlyProfile ? .primaryAction : .profile(profile.id))
                        }
                    } label: {
                        Text("Add Profile", comment: "Button on the Review Profile screen that adds the received or downloaded profile.")
                    }
                    .accessibilityIdentifier("review.add")
                    Button(action: cancel) {
                        Text("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
                    }
                    .accessibilityIdentifier("review.cancel")
                }
            }
        }
        .navigationTitle(Text("Add “\(candidate.name)”?",
                              comment: "Title of the screen that shows a received or downloaded profile before it is added. The placeholder is the profile's name."))
    }
}
