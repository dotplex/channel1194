// The Send from iPhone or Computer screen: the address, QR code and code for a phone or
// laptop, while the app serves the page. When a profile arrives, the same screen becomes
// Review Profile, so that the session lives exactly as long as this one entry of the
// navigation stack. Back on Review Profile does what its Cancel does: a new code on this
// screen. Cancel and Back on the screen itself return to the Add OpenVPN Profile page.

import AppCore
import ImportServer
import SwiftUI

extension EnvironmentValues {
    /// Where the page listens; only the simulator's test mode changes it.
    @Entry var importListening = ImportSession.Listening.localNetwork
    #if targetEnvironment(simulator)
    /// An address that the Send from iPhone or Computer screen shows instead of the real
    /// one; only the simulator's test mode sets it, to check the layout with the longest
    /// address.
    @Entry var importShownAddress: String?
    #endif
}

struct SendProfileView: View {
    @Environment(\.importListening) private var listening

    var body: some View {
        ImportScreen(listening: listening)
    }
}

private struct ImportScreen: View {
    @State private var flow: ImportFlow
    @Environment(ProfileStore.self) private var store

    init(listening: ImportSession.Listening) {
        _flow = State(initialValue: ImportFlow(listening: listening))
    }

    var body: some View {
        let phase = flow.phase
        // A stack, not a Group: the visibility must belong to the screen, not to each
        // phase's views.
        ZStack {
            if case .reviewing(let candidate) = phase {
                ReviewProfileContent(candidate: candidate, showsSignInHint: flow.expectsCredentials,
                                     addFailed: flow.addFailed, add: { await flow.add(to: store) },
                                     cancel: { flow.cancelReview() })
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

// MARK: - Send from iPhone or Computer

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
                    Text("Waiting for a profile…", comment: "Below the QR code on the Send from iPhone or Computer screen.")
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
                            Text("Try Again", comment: "Button that tries again: starting the page on the Send from iPhone or Computer screen, or reading the VPN settings on the main screen.")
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
        .navigationTitle(Text(AddProfileText.sendTitle))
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
                     comment: "Step 1 on the Send from iPhone or Computer screen.")
            }
            StepRow(number: 2) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Scan the code, or open",
                         comment: "Step 2 on the Send from iPhone or Computer screen, first part. A web address follows on the next line, then “and enter the code” and a six-digit code.")
                    AddressText(address: address)
                    Text("and enter the code",
                         comment: "Step 2 on the Send from iPhone or Computer screen, second part. A six-digit code follows on the next line.")
                    Text(verbatim: invitation.spacedCode)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("addProfile.code")
                }
            }
            StepRow(number: 3) {
                Text("Choose your .ovpn file.", comment: "Step 3 on the Send from iPhone or Computer screen.")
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
            .accessibilityLabel(Text("QR code", comment: "Accessibility label of the QR code on the Send from iPhone or Computer screen."))
            .accessibilityIdentifier("addProfile.qrCode")
    }
}

extension ImportSession.Failure {
    var sentence: LocalizedStringResource {
        switch self {
        case .noNetworkAddress:
            AddProfileText.noNetworkConnection
        case .couldNotListen:
            LocalizedStringResource("The page for adding a profile could not be started.",
                                    comment: "Send from iPhone or Computer screen: the app could not serve the page for the phone or computer.")
        }
    }
}
