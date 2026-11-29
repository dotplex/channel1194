// The main screen: the connection's status on the left, the main button and the list on
// the right. Without profiles it shows what is needed and offers Add Profile. When the VPN
// settings could not be read, it says so and offers Try Again instead.

import AppCore
import Shared
import SwiftUI

struct MainView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(ConnectionModel.self) private var connection

    var body: some View {
        SplitLayout {
            if store.loadFailed {
                LoadFailedStatus()
            } else if store.profiles.isEmpty {
                FirstLaunchStatus()
            } else {
                ConnectionStatus()
            }
        } content: {
            if store.loadFailed {
                LoadFailedList()
            } else if store.profiles.isEmpty {
                FirstLaunchList()
            } else {
                MainList()
            }
        }
        .visibility { connection.isVisible = $0 }
    }
}

// MARK: - First launch

private struct FirstLaunchStatus: View {
    var body: some View {
        VStack(spacing: 30) {
            StatusSymbol(name: AppInfo.symbolName)
            Text("No Profile Yet", comment: "Title of the main screen before any profile was added.")
                .font(.title2)
                .accessibilityIdentifier("status.title")
            Text("Add an OpenVPN profile (an .ovpn file) from your VPN provider or your own server to connect this Apple TV.",
                 comment: "Main screen before any profile was added. OpenVPN is a protocol name and .ovpn a file extension; do not translate them.")
                .multilineTextAlignment(.center)
            Text("\(AppInfo.name) collects no data. Your profiles and passwords stay on this Apple TV. See Settings, Privacy Policy.",
                 comment: "Short privacy declaration on the first main screen. The placeholder is the app's name.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("status.declaration")
        }
    }
}

private struct FirstLaunchList: View {
    @Environment(Navigator.self) private var navigator

    var body: some View {
        List {
            Button {
                navigator.push(.addProfile)
            } label: {
                Text("Add OpenVPN Profile", comment: "Button on the main screen before any profile was added, and the title of the screen for adding a profile. OpenVPN is a protocol name; do not translate it.")
            }
            .accessibilityIdentifier("main.addProfile")
            NavigationLink(value: Route.settings) {
                Text("Settings", comment: "Row and screen title: the Settings screen.")
            }
            .accessibilityIdentifier("main.settings")
        }
    }
}

// MARK: - Failed load

private struct LoadFailedStatus: View {
    var body: some View {
        VStack(spacing: 30) {
            StatusSymbol(name: "exclamationmark.triangle", isDimmed: true)
            Text("The VPN settings of this Apple TV could not be read.",
                 comment: "Main screen: reading the system's VPN settings failed at launch, so the app cannot tell which profiles exist.")
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("status.loadFailure")
        }
    }
}

private struct LoadFailedList: View {
    @Environment(ProfileStore.self) private var store

    var body: some View {
        List {
            Button {
                Task { try? await store.reload() }
            } label: {
                Text("Try Again", comment: "Button that tries again: starting the page on the Add Profile screen, or reading the VPN settings on the main screen.")
            }
            .accessibilityIdentifier("main.tryAgain")
            NavigationLink(value: Route.settings) {
                Text("Settings", comment: "Row and screen title: the Settings screen.")
            }
            .accessibilityIdentifier("main.settings")
        }
    }
}

// MARK: - Status

private struct ConnectionStatus: View {
    @Environment(ConnectionModel.self) private var connection
    @Environment(\.locale) private var locale

    var body: some View {
        let state = connection.state
        let failure = state == .notConnected ? connection.failure : nil
        VStack(spacing: 30) {
            StatusSymbol(name: state.symbolName(failed: failure != nil), isDimmed: state != .connected,
                         isPulsing: state.isTransient)
            VStack(spacing: 10) {
                Text(state.title)
                    .font(.title2)
                    .accessibilityIdentifier("status.title")
                if case .connecting(let step) = state {
                    Text(step.title)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("status.step")
                }
                if let name = connection.activeProfile?.name {
                    Text(verbatim: name)
                        .accessibilityIdentifier("status.profile")
                }
            }
            if let failure {
                Text(failure.reason.sentence(for: connection.activeProfile))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("status.failure")
            }
            Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 8) {
                if let host = connection.serverHost {
                    InfoRow(LocalizedStringResource("Server", comment: "Row label: the VPN server's host name."),
                            value: host, identifier: "detail.server")
                }
                if let details = connection.details {
                    if let since = details.connectedSince {
                        InfoRow(label: LocalizedStringResource("Since", comment: "Row label: how long the connection has been up."),
                                identifier: "detail.since") {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(verbatim: Formatting.duration(from: since, to: context.date, locale: locale))
                            }
                        }
                    }
                    if let address = details.tunnelAddressIPv4 {
                        InfoRow(LocalizedStringResource("IPv4", comment: "Row label: the tunnel's IPv4 address."),
                                value: address, identifier: "detail.ipv4")
                    }
                    if let address = details.tunnelAddressIPv6 {
                        InfoRow(LocalizedStringResource("IPv6", comment: "Row label: the tunnel's IPv6 address."),
                                value: address, identifier: "detail.ipv6")
                    }
                    InfoRow(LocalizedStringResource("Received", comment: "Row label: bytes received through the tunnel."),
                            value: Formatting.byteCount(details.bytesReceived, locale: locale), identifier: "detail.received")
                    InfoRow(LocalizedStringResource("Sent", comment: "Row label: bytes sent through the tunnel."),
                            value: Formatting.byteCount(details.bytesSent, locale: locale), identifier: "detail.sent")
                }
            }
        }
    }
}

/// The large symbol at the top of an information area.
struct StatusSymbol: View {
    let name: String
    var isDimmed = false
    var isPulsing = false

    var body: some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .frame(height: 180)
            .foregroundStyle(isDimmed ? HierarchicalShapeStyle.secondary : .primary)
            .symbolEffect(.pulse, isActive: isPulsing)
            .accessibilityHidden(true)
    }
}

// MARK: - List

private struct MainList: View {
    @Environment(ProfileStore.self) private var store
    @Environment(ConnectionModel.self) private var connection
    @Environment(Navigator.self) private var navigator
    @FocusState private var focus: Row?

    /// The rows that take the focus.
    private enum Row: Hashable {
        case primaryAction
        case profile(UUID)
        case addProfile
        case log
        case settings
    }

    var body: some View {
        let action = connection.primaryAction
        List {
            Section {
                // One button whose title follows the state, so that focus stays on it from
                // Connect to Cancel to Disconnect and back. While disconnecting there is no
                // action: the button is dimmed but keeps focus. Connect opens Sign In first
                // when the profile needs input.
                Button {
                    if action == .connect, let prompt = connection.signInPrompt(forConnecting: nil) {
                        navigator.push(.signIn(prompt.profileID))
                    } else {
                        Task { await connection.performPrimaryAction() }
                    }
                } label: {
                    Text((action ?? .disconnect).title)
                        .foregroundStyle(action == nil ? HierarchicalShapeStyle.secondary : .primary)
                }
                .focused($focus, equals: .primaryAction)
                .accessibilityIdentifier("main.primaryAction")
            }
            Section {
                ForEach(store.profiles) { profile in
                    NavigationLink(value: Route.profile(profile.id)) {
                        ProfileRow(profile: profile)
                    }
                    .focused($focus, equals: .profile(profile.id))
                    .accessibilityIdentifier("main.profile.\(profile.name)")
                }
                Button {
                    navigator.push(.addProfile)
                } label: {
                    Text("Add Profile…", comment: "Row in the list of profiles that opens the screen for adding one.")
                }
                .focused($focus, equals: .addProfile)
                .accessibilityIdentifier("main.addProfile")
            } header: {
                Text("Profiles", comment: "Header of the list of profiles.")
            }
            Section {
                NavigationLink(value: Route.log) {
                    Text("Log", comment: "Row and screen title: the connection log.")
                }
                .focused($focus, equals: .log)
                .accessibilityIdentifier("main.log")
                NavigationLink(value: Route.settings) {
                    Text("Settings", comment: "Row and screen title: the Settings screen.")
                }
                .focused($focus, equals: .settings)
                .accessibilityIdentifier("main.settings")
            }
        }
        // Coming back, the system restores the focus to the row the user left Main from,
        // after the transition. When the screen left asked for another place (the main
        // button after a connect started elsewhere, a new profile's row after adding it),
        // the focus is moved there as soon as it lands. The profiles are sorted by the date
        // added, so a new profile's row stands last, above "Add Profile…".
        .onChange(of: focus) { _, row in
            guard let request = navigator.focusRequest, let row else { return }
            let target: Row
            switch request {
            case .primaryAction:
                target = .primaryAction
            case .profile(let id):
                guard store.profile(id) != nil else {
                    // The profile is gone: the focus stays where the system put it.
                    navigator.focusRequest = nil
                    return
                }
                target = .profile(id)
            }
            if row == target {
                navigator.focusRequest = nil
            } else {
                focus = target
            }
        }
    }
}

private struct ProfileRow: View {
    let profile: Profile
    @Environment(ProfileStore.self) private var store
    @Environment(ConnectionModel.self) private var connection

    var body: some View {
        let isLastUsed = store.lastUsedID == profile.id
        let isConnected = connection.state == .connected && store.activeProfileID == profile.id
        HStack(spacing: 20) {
            Image(systemName: "checkmark")
                .opacity(isLastUsed ? 1 : 0)
                .accessibilityHidden(true)
            Text(verbatim: profile.name)
            Spacer()
            if isConnected {
                Text(ConnectionState.connected.title)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isLastUsed ? .isSelected : [])
    }
}

// MARK: - Visibility

extension View {
    /// Calls `update` with whether the screen is on screen while the app is active.
    func visibility(_ update: @escaping (Bool) -> Void) -> some View {
        modifier(VisibilityModifier(update: update))
    }
}

private struct VisibilityModifier: ViewModifier {
    let update: (Bool) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            .onChange(of: isOnScreen && scenePhase == .active, initial: true) { _, visible in
                update(visible)
            }
    }
}
