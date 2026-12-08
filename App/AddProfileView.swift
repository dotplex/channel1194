// The Add OpenVPN Profile page: the two ways a profile gets to this Apple TV, each a row with
// its explanation below it. Both entry points on Main open it; Back returns to Main.

import SwiftUI

struct AddProfileView: View {
    var body: some View {
        SplitLayout {
            VStack(spacing: 30) {
                StatusSymbol(name: AppInfo.symbolName)
                Text("Choose how your .ovpn file gets to this Apple TV.",
                     comment: "Add OpenVPN Profile page, beside the two ways of adding a profile. .ovpn is a file extension; do not translate it.")
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("addOptions.hint")
            }
        } content: {
            List {
                Section {
                    NavigationLink(value: Route.sendProfile) {
                        Text(AddProfileText.sendTitle)
                    }
                    .accessibilityIdentifier("addOptions.send")
                } footer: {
                    Text("Scan a code and choose the file on a device in the same network.",
                         comment: "Add OpenVPN Profile page, below the row Send from iPhone or Computer: what that way of adding a profile asks of the user.")
                        .accessibilityIdentifier("addOptions.sendExplanation")
                }
                Section {
                    NavigationLink(value: Route.downloadProfile) {
                        Text("Download from Web Address",
                             comment: "Row on the Add OpenVPN Profile page that opens the screen for downloading a profile from a typed web address.")
                    }
                    .accessibilityIdentifier("addOptions.download")
                } footer: {
                    Text("Type the address of the file on this Apple TV.",
                         comment: "Add OpenVPN Profile page, below the row Download from Web Address: what that way of adding a profile asks of the user.")
                        .accessibilityIdentifier("addOptions.downloadExplanation")
                }
            }
        }
        .navigationTitle(Text(AddProfileText.title))
    }
}

/// Texts of the screens for adding a profile that are used in more than one place, each
/// with one comment.
enum AddProfileText {
    static var title: LocalizedStringResource {
        LocalizedStringResource("Add OpenVPN Profile", comment: "Button on the main screen before any profile was added, and the title of the page that offers the ways of adding a profile. OpenVPN is a protocol name; do not translate it.")
    }

    static var sendTitle: LocalizedStringResource {
        LocalizedStringResource("Send from iPhone or Computer", comment: "Row on the Add OpenVPN Profile page, and the title of the screen it opens, which shows a QR code and an address for sending a profile from a phone or computer in the same network.")
    }

    static var noNetworkConnection: LocalizedStringResource {
        LocalizedStringResource("This Apple TV has no network connection.",
                                comment: "Send from iPhone or Computer screen: the page for the phone or computer cannot be offered. Download Profile screen: the profile cannot be downloaded.")
    }
}
