// The Settings screen with Connect On Demand and About, and the Privacy Policy screen.

import AppCore
import SwiftUI

struct SettingsView: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(ProfileStore.self) private var store

    var body: some View {
        @Bindable var settings = settings
        SplitLayout {
            VStack(spacing: 30) {
                StatusSymbol(name: AppInfo.symbolName)
                VStack(spacing: 10) {
                    Text(verbatim: AppInfo.name)
                        .font(.title2)
                        .accessibilityIdentifier("settings.name")
                    Text("Version \(AppInfo.version) (\(AppInfo.build))",
                         comment: "The app's version and build number.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.version")
                }
                // At the largest text sizes a line no longer fits. The addresses are kept whole,
                // so that the line breaks before the address rather than after one of its
                // slashes.
                VStack(spacing: 10) {
                    Text("Source code: \(AppInfo.sourceCodeAddress.keptWhole)",
                         comment: "The address of the app's source code, to type in a browser.")
                    Text("Support: \(AppInfo.supportAddress.keptWhole)",
                         comment: "The address of the support page, to type in a browser.")
                }
                .font(.callout)
                Text("Not affiliated with OpenVPN Inc.",
                     comment: "Disclaimer in Settings. OpenVPN Inc. is a company name; do not translate it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        } content: {
            List {
                Section {
                    Toggle(isOn: $settings.connectOnDemand) {
                        Text("Connect On Demand", comment: "Setting: connect automatically whenever the Apple TV needs the network.")
                    }
                    .accessibilityIdentifier("settings.onDemand")
                } footer: {
                    if settings.connectOnDemand, let restriction = settings.onDemandRestriction,
                       let profile = store.profile(restriction.profileID) {
                        Text(restriction.reason.sentence(profileName: profile.name))
                            .accessibilityIdentifier("settings.onDemandNote")
                    }
                }
                Section {
                    NavigationLink(value: Route.privacyPolicy) {
                        Text("Privacy Policy", comment: "Row and screen title: the privacy policy.")
                    }
                    .accessibilityIdentifier("settings.privacy")
                    NavigationLink(value: Route.licenses) {
                        Text("Licenses", comment: "Row and screen title: the licenses of the bundled open-source software.")
                    }
                    .accessibilityIdentifier("settings.licenses")
                } header: {
                    Text("About", comment: "Header of the section about the app.")
                }
            }
        }
        .navigationTitle(Text("Settings", comment: "Row and screen title: the Settings screen."))
    }
}

private extension String {
    /// The text with a word joiner after each slash, where a line may otherwise break.
    var keptWhole: String {
        replacingOccurrences(of: "/", with: "/\u{2060}")
    }
}

extension StartWithoutUserRestriction {
    /// Why Connect On Demand is not in use with the profile used last.
    func sentence(profileName: String) -> LocalizedStringResource {
        switch self {
        case .inputAtEveryConnect:
            LocalizedStringResource("Not used with “\(profileName)”, which asks for sign-in details each time it connects.",
                                    comment: "Below the Connect On Demand switch: the profile used last asks for a code or a password at every connect, so the system cannot start it. The placeholder is the profile's name.")
        case .credentialsNotStored:
            LocalizedStringResource("Not used with “\(profileName)” until its sign-in details are saved.",
                                    comment: "Below the Connect On Demand switch: the profile used last needs a user name or password that is not saved, so the system cannot start it. The placeholder is the profile's name.")
        }
    }
}

struct PrivacyPolicyView: View {
    @State private var document = TextDocument.bundled(["PRIVACY.md"])

    var body: some View {
        DocumentView(document: document)
            .navigationTitle(Text("Privacy Policy", comment: "Row and screen title: the privacy policy."))
    }
}
