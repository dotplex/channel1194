// The Add Profile screen: the address, QR code and code for a phone or laptop, while the
// app serves the page. When a profile arrives, the same screen becomes Review Profile, so
// that the session lives exactly as long as this one entry of the navigation stack. Back on
// Review Profile does what its Cancel does: a new code on Add Profile.

import AppCore
import ImportServer
import SwiftUI

extension EnvironmentValues {
    /// Where the page listens; only the simulator's test mode changes it.
    @Entry var importListening = ImportSession.Listening.localNetwork
    #if targetEnvironment(simulator)
    /// An address that Add Profile shows instead of the real one; only the simulator's test
    /// mode sets it, to check the layout with the longest address.
    @Entry var importShownAddress: String?
    #endif
}

struct AddProfileView: View {
    @Environment(\.importListening) private var listening

    var body: some View {
        ImportScreen(listening: listening)
    }
}

private struct ImportScreen: View {
    @State private var flow: ImportFlow

    init(listening: ImportSession.Listening) {
        _flow = State(initialValue: ImportFlow(listening: listening))
    }

    var body: some View {
        let phase = flow.phase
        // A stack, not a Group: the visibility must belong to the screen, not to each
        // phase's views.
        ZStack {
            if case .reviewing(let candidate) = phase {
                ReviewProfileContent(flow: flow, candidate: candidate)
            } else {
                AddProfileContent(flow: flow, phase: phase)
            }
        }
        .onExitCommand(perform: phase.isReviewing ? { flow.cancelReview() } : nil)
        .visibility { flow.setVisible($0) }
    }
}

private extension ImportFlow.Phase {
    var isReviewing: Bool {
        if case .reviewing = self { true } else { false }
    }
}

// MARK: - Add Profile

private struct AddProfileContent: View {
    let flow: ImportFlow
    let phase: ImportFlow.Phase
    @Environment(Navigator.self) private var navigator

    var body: some View {
        SplitLayout(infoAlignment: phase.isWaiting ? .top : .center) {
            switch phase {
            case .waiting(let invitation):
                VStack(spacing: 40) {
                    if let image = flow.qrImage(for: invitation) {
                        QRCodeView(image: image)
                    }
                    Text("Waiting for a profile…", comment: "Below the QR code on the Add Profile screen.")
                        .foregroundStyle(.secondary)
                }
            case .failed(let failure):
                VStack(spacing: 30) {
                    StatusSymbol(name: "exclamationmark.triangle", isDimmed: true)
                    Text(failure.sentence)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("addProfile.failure")
                }
            case .starting, .reviewing:
                ProgressView()
            }
        } content: {
            // Little spacing: the grouped list adds its own space above its first row, which
            // also leaves the focused Cancel room to grow at the top.
            VStack(alignment: .leading, spacing: 20) {
                if case .waiting(let invitation) = phase {
                    ImportSteps(invitation: invitation)
                }
                List {
                    if case .failed = phase {
                        Button {
                            flow.tryAgain()
                        } label: {
                            Text("Try Again", comment: "Button that tries again: starting the page on the Add Profile screen, or reading the VPN settings on the main screen.")
                        }
                        .accessibilityIdentifier("addProfile.tryAgain")
                    }
                    Button {
                        navigator.pop()
                    } label: {
                        Text("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
                    }
                    .accessibilityIdentifier("addProfile.cancel")
                }
            }
        }
        .navigationTitle(Text("Add OpenVPN Profile", comment: "Button on the main screen before any profile was added, and the title of the screen for adding a profile. OpenVPN is a protocol name; do not translate it."))
    }
}

private extension ImportFlow.Phase {
    var isWaiting: Bool {
        if case .waiting = self { true } else { false }
    }
}

/// The three numbered steps. The address and the code stand on lines of their own, large
/// enough to read from across the room.
private struct ImportSteps: View {
    let invitation: ImportSession.Invitation
    #if targetEnvironment(simulator)
    @Environment(\.importShownAddress) private var shownAddress
    #endif

    private var address: String {
        #if targetEnvironment(simulator)
        if let shownAddress { return shownAddress }
        #endif
        return invitation.address
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 30, verticalSpacing: 30) {
            StepRow(number: 1) {
                Text("Connect your iPhone or computer to the same network as this Apple TV.",
                     comment: "Step 1 on the Add Profile screen.")
            }
            StepRow(number: 2) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Scan the code, or open",
                         comment: "Step 2 on the Add Profile screen, first part. A web address follows on the next line, then “and enter the code” and a six-digit code.")
                    AddressText(address: address)
                    Text("and enter the code",
                         comment: "Step 2 on the Add Profile screen, second part. A six-digit code follows on the next line.")
                    Text(verbatim: invitation.spacedCode)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("addProfile.code")
                }
            }
            StepRow(number: 3) {
                Text("Choose your .ovpn file.", comment: "Step 3 on the Add Profile screen.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The address to type. It stands on one line, shrunk to no less than 60 % if it must be.
/// An IPv6 address that does not fit on one line at full size stands on two instead, broken
/// after a colon between two groups where the lines are most even, so that no group is
/// split: each of the two lines of the longest IPv6 address is no longer than the longest
/// IPv4 address with its port, which fits on one line at every text size.
private struct AddressText: View {
    let address: String

    var body: some View {
        Group {
            if let lines = ImportSession.Invitation.lines(of: address) {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: address)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(verbatim: "\(lines.first)\n\(lines.second)")
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
            } else {
                Text(verbatim: address)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .font(.title3.weight(.semibold))
        // The address in one piece, also when it stands on two lines.
        .accessibilityLabel(Text(verbatim: address))
        .accessibilityIdentifier("addProfile.address")
    }
}

private struct StepRow<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content

    var body: some View {
        GridRow {
            Text(number, format: .number)
                .font(.headline)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // The flexible frame lets the text take the whole width the numbers leave. A
            // grid offers each column an equal share of its width, and a column of plain text
            // keeps only what it needs of that share: without the frame the steps wrap within
            // half the list's column, and at the largest text sizes they grow too tall for the
            // screen.
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The QR code, black on white with its quiet zone in either appearance. Each module is a
/// whole number of points, drawn without smoothing, so that the edges stay sharp.
private struct QRCodeView: View {
    let image: CGImage
    /// About a third of the screen's height: easy to scan from a sofa.
    private static let targetSide = 520

    var body: some View {
        let pointsPerModule = max(1, Self.targetSide / max(1, image.width))
        let side = CGFloat(image.width * pointsPerModule)
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.none)
            .frame(width: side, height: side)
            .accessibilityLabel(Text("QR code", comment: "Accessibility label of the QR code on the Add Profile screen."))
            .accessibilityIdentifier("addProfile.qrCode")
    }
}

extension ImportSession.Failure {
    var sentence: LocalizedStringResource {
        switch self {
        case .noNetworkAddress:
            LocalizedStringResource("This Apple TV has no network connection.",
                                    comment: "Add Profile screen: the page for the phone or computer cannot be offered.")
        case .couldNotListen:
            LocalizedStringResource("The page for adding a profile could not be started.",
                                    comment: "Add Profile screen: the app could not serve the page for the phone or computer.")
        }
    }
}

// MARK: - Review Profile

private struct ReviewProfileContent: View {
    let flow: ImportFlow
    let candidate: ProfileCandidate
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
                if flow.expectsCredentials {
                    Text("Enter the sign-in details on your iPhone or computer now, or later on this Apple TV.",
                         comment: "Review Profile screen, below the rows, while the page on the phone or computer may still send the user name and passwords.")
                        .accessibilityIdentifier("review.signInHint")
                }
                if flow.addFailed {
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
                            guard let profile = await flow.add(to: store) else { return }
                            // Main puts the focus on the new profile's row. When it is the
                            // only profile, on the main button instead, which connects it in
                            // one press.
                            let isOnlyProfile = store.profiles.map(\.id) == [profile.id]
                            navigator.popToRoot(focusing: isOnlyProfile ? .primaryAction : .profile(profile.id))
                        }
                    } label: {
                        Text("Add Profile", comment: "Button on the Review Profile screen that adds the received profile.")
                    }
                    .accessibilityIdentifier("review.add")
                    Button {
                        flow.cancelReview()
                    } label: {
                        Text("Cancel", comment: "Button that cancels: stops a connection attempt, keeps the profile in the confirmation before deleting it, or leaves adding a profile.")
                    }
                    .accessibilityIdentifier("review.cancel")
                }
            }
        }
        .navigationTitle(Text("Add “\(candidate.name)”?",
                              comment: "Title of the screen that shows a received profile before it is added. The placeholder is the profile's name."))
    }
}
