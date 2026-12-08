// The Download Profile screen: a field for the web address of a profile, Download and
// Cancel. While the download runs, Download stays in place, dimmed and without effect, so
// that the focus does not jump; Cancel and Back end the download and leave. A profile that
// arrives turns the same screen into Review Profile, whose Cancel and Back return to the
// field with the address still in it.

import AppCore
import SwiftUI

extension EnvironmentValues {
    /// Downloads a profile from a typed address; only the simulator's test mode replaces it.
    @Entry var profileDownloader = ProfileDownloader(userAgent: AppInfo.userAgent)
}

struct DownloadProfileView: View {
    @State private var flow = DownloadFlow()
    @Environment(ProfileStore.self) private var store

    var body: some View {
        let phase = flow.phase
        // A stack, not a Group: the visibility must belong to the screen, not to each
        // phase's views.
        ZStack {
            if case .reviewing(let candidate) = phase {
                ReviewProfileContent(candidate: candidate, addFailed: flow.addFailed,
                                     add: { await flow.add(to: store) },
                                     cancel: { flow.cancelReview() })
            } else {
                DownloadContent(flow: flow)
            }
        }
        .onExitCommand(perform: phase.isReviewing ? { flow.cancelReview() } : nil)
        // Leaving the screen or the foreground ends a download.
        .visibility { visible in
            if !visible { flow.cancelDownload() }
        }
    }
}

private extension DownloadFlow.Phase {
    var isReviewing: Bool {
        if case .reviewing = self { true } else { false }
    }
}

private struct DownloadContent: View {
    @Bindable var flow: DownloadFlow
    @Environment(Navigator.self) private var navigator
    @Environment(\.profileDownloader) private var downloader
    @FocusState private var focus: Focus?
    /// The keyboard is open for the address field: the field gave up the focus to it.
    @State private var isEditing = false

    private enum Focus: Hashable {
        case address
        case download
    }

    var body: some View {
        SplitLayout {
            DownloadStatus(phase: flow.phase)
        } content: {
            List {
                Section {
                    TextField(text: $flow.address, prompt: Text(verbatim: "example.com/home.ovpn")) {
                        Text(Self.addressLabel)
                    }
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .address)
                    .accessibilityIdentifier("download.address")
                } header: {
                    // The field's label above it, in its own case, as on the Sign In screen.
                    Text(Self.addressLabel)
                        .textCase(nil)
                }
                Section {
                    Button {
                        if flow.isAddressEmpty {
                            focus = .address
                        } else {
                            flow.download(with: downloader)
                        }
                    } label: {
                        Text("Download", comment: "Button on the Download Profile screen that downloads the profile from the typed web address.")
                            .foregroundStyle(flow.isDownloading ? HierarchicalShapeStyle.secondary : .primary)
                    }
                    .focused($focus, equals: .download)
                    .accessibilityIdentifier("download.download")
                    Button {
                        flow.cancelDownload()
                        navigator.pop()
                    } label: {
                        Text("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
                    }
                    .accessibilityIdentifier("download.cancel")
                }
            }
        }
        .defaultFocus($focus, .address)
        // While the system keyboard is open, no element of the screen has the focus; when it
        // closes, by its return key or by Menu, the system gives the focus back to the field.
        // With an address typed, it goes on to Download, so that the next Select downloads.
        .onChange(of: focus) { old, new in
            if old == .address && new == nil {
                isEditing = true
            } else if isEditing && new == .address {
                isEditing = false
                if !flow.isAddressEmpty { focus = .download }
            } else if new != nil {
                isEditing = false
            }
        }
        .navigationTitle(Text("Download Profile", comment: "Title of the screen for downloading a profile from a typed web address."))
    }

    private static var addressLabel: LocalizedStringResource {
        LocalizedStringResource("Web Address", comment: "Field label on the Download Profile screen: the web address of the profile to download.")
    }
}

/// The left side: the hint, the download under way, or why the last one gave no profile.
private struct DownloadStatus: View {
    let phase: DownloadFlow.Phase

    var body: some View {
        VStack(spacing: 30) {
            if phase == .downloading {
                ProgressView()
                Text("Downloading…", comment: "Download Profile screen, while the profile is being downloaded.")
                    .accessibilityIdentifier("download.progress")
            } else if let sentence = failureSentence {
                StatusSymbol(name: "exclamationmark.triangle", isDimmed: true)
                Text(sentence)
                    .accessibilityIdentifier("download.failure")
            } else {
                StatusSymbol(name: "arrow.down.circle")
                Text("Enter the web address of your .ovpn file. Only HTTPS addresses work; you can leave out “https://”.",
                     comment: "Download Profile screen, beside the address field. .ovpn is a file extension and https:// the start of a web address; do not translate them.")
                    .accessibilityIdentifier("download.hint")
            }
        }
        .multilineTextAlignment(.center)
    }

    private var failureSentence: LocalizedStringResource? {
        if case .entering(let failure?) = phase { failure.sentence } else { nil }
    }
}

extension ProfileDownloadFailure {
    /// The sentence on the Download Profile screen; nil for a cancelled download, which
    /// shows nothing.
    var sentence: LocalizedStringResource? {
        switch self {
        case .notAnAddress:
            LocalizedStringResource("This is not a web address. Enter one such as example.com/home.ovpn.",
                                    comment: "Download Profile screen: the typed text cannot be read as a web address. example.com/home.ovpn is an example address; do not translate it.")
        case .notHTTPS:
            LocalizedStringResource("Only addresses that start with “https://” can be used.",
                                    comment: "Download Profile screen: the address, or the address it led to, does not use HTTPS. https:// is the start of a web address; do not translate it.")
        case .noConnection:
            AddProfileText.noNetworkConnection
        case .noAnswer:
            LocalizedStringResource("No answer from this address. Check the address and the network connection of this Apple TV.",
                                    comment: "Download Profile screen: the server was not found or did not answer in time.")
        case .serverNotVerified:
            LocalizedStringResource("The server at this address could not be verified. Nothing was downloaded.",
                                    comment: "Download Profile screen: the server's certificate was not accepted, so the connection was not made.")
        case .status(let status):
            LocalizedStringResource("The server answered with error \(status). Check the address.",
                                    comment: "Download Profile screen: the server answered with an HTTP error. The placeholder is the error's number, such as 404.")
        case .tooLarge, .refused(.tooLarge):
            LocalizedStringResource("The file at this address is too large to be a profile.",
                                    comment: "Download Profile screen: the downloaded file is larger than any profile.")
        case .noProfile, .refused(.notText), .refused(.empty), .refused(.unreadable):
            LocalizedStringResource("There is no profile at this address. The address must lead to the .ovpn file itself.",
                                    comment: "Download Profile screen: the address leads to something other than a profile, such as a web page. .ovpn is a file extension; do not translate it.")
        case .refused(.refersToFiles(let files)):
            LocalizedStringResource("This profile refers to separate files: \(files.joined(separator: ", ")). Use a profile that contains its certificates and keys.",
                                    comment: "Download Profile screen: the profile names certificate or key files instead of containing them. The placeholder is the list of file names, such as “ca.crt, client.key”.")
        case .refused(.needsExternalCertificate):
            LocalizedStringResource("This profile has no client certificate and key of its own.",
                                    comment: "Download Profile screen: the profile expects its certificate and key from elsewhere, which this app does not support.")
        case .refused(.unusableDirectives(let names)):
            names.count == 1
                ? LocalizedStringResource("This profile has a line that this app cannot use: \(names.joined(separator: ", ")).",
                                          comment: "Download Profile screen: the profile has one line on which the connection would end. The placeholder is the line's first word, such as “topology”.")
                : LocalizedStringResource("This profile has lines that this app cannot use: \(names.joined(separator: ", ")).",
                                          comment: "Download Profile screen: the profile has lines on which the connection would end. The placeholder is the list of the lines' first words, such as “topology, verify-hash”.")
        case .refused(.certificateExpired(let expiry)):
            LocalizedStringResource("The certificate in this profile expired on \(expiry, format: .profileDay). Ask for a new profile.",
                                    comment: "Download Profile screen: the profile's client certificate has expired. The placeholder is a date, such as “22 February 2027”.")
        case .cancelled:
            nil
        }
    }
}
