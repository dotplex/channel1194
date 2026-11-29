// The connection as the main screen shows it. The model follows the system: the status of
// the configurations, and while a session runs and the screen is visible, the extension's
// TunnelStatus, asked for about once a second. Connecting, cancelling and disconnecting go
// through the system, so a connection switched on or off elsewhere shows up the same way.
//
// Sign-in: before Connect the screen asks `signInPrompt(forConnecting:)` whether the Sign In
// screen must appear. It must when a value the profile needs is not stored, when the
// profile asks for a code, or when the profile's last attempt failed for its sign-in
// (remembered until a session of the profile connects or a new entry is given, not across
// a restart of the app). `connect(_:entry:)` stores the entry by the Save Password choice
// and starts the session with what was typed.
//
// Certificate: a profile whose client certificate is expired or not valid yet, by the dates
// stored with it and the store's clock, is not started; the attempt fails at once with the
// failure the extension would end it with. Such a profile is not asked for its sign-in
// first, since nothing typed could make it connect.

import Foundation
import Observation
import Shared

/// The step shown below "Connecting…".
public enum ConnectingStep: String, Sendable, Equatable, CaseIterable {
    case preparing
    case resolving
    case contacting
    case authenticating
}

/// The state of the status area.
public enum ConnectionState: Sendable, Equatable {
    case notConnected
    case connecting(ConnectingStep)
    case connected
    case reconnecting
    case disconnecting
}

/// The main button, and the button of a profile on its Profile screen.
public enum ConnectionAction: Sendable, Equatable {
    case connect
    /// Stops an attempt that is not connected yet.
    case cancel
    case disconnect
}

/// What the rows show while connected.
public struct ConnectionDetails: Sendable, Equatable {
    public var serverHost: String
    public var connectedSince: Date?
    public var tunnelAddressIPv4: String?
    public var tunnelAddressIPv6: String?
    public var bytesReceived: Int64
    public var bytesSent: Int64

    public init(serverHost: String, connectedSince: Date? = nil, tunnelAddressIPv4: String? = nil,
                tunnelAddressIPv6: String? = nil, bytesReceived: Int64 = 0, bytesSent: Int64 = 0) {
        self.serverHost = serverHost
        self.connectedSince = connectedSince
        self.tunnelAddressIPv4 = tunnelAddressIPv4
        self.tunnelAddressIPv6 = tunnelAddressIPv6
        self.bytesReceived = bytesReceived
        self.bytesSent = bytesSent
    }
}

@MainActor
@Observable
public final class ConnectionModel {
    /// The last TunnelStatus of the active session, while one runs.
    public private(set) var tunnelStatus: TunnelStatus?
    /// Why the last attempt failed or the last session ended by itself. Cleared when a new
    /// attempt starts. Never `cancelled`.
    public private(set) var failure: TunnelFailure?
    /// The profile being started, from the tap on Connect until the system reports the
    /// session or the start fails.
    public private(set) var pendingProfileID: UUID?

    /// Profiles whose last attempt failed for their sign-in: rejected credentials, a
    /// rejected private-key password, or values the session did not get.
    private var signInFailures: [UUID: TunnelFailure.Reason] = [:]

    /// Whether the screen showing the connection is visible. While it is and a session
    /// runs, the model asks the extension for its status.
    public var isVisible = false {
        didSet { if isVisible != oldValue { updatePolling() } }
    }

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let settings: SettingsModel?
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let pollSlot = TaskSlot()
    @ObservationIgnored private var pollHandle: VPNConfigurationHandle?
    @ObservationIgnored private var lastStep = ConnectingStep.preparing
    @ObservationIgnored private var lastConnectedSince: Date?
    /// Increases with every attempt; a late answer for an older attempt is dropped.
    @ObservationIgnored private var generation = 0
    /// The profile whose start was cancelled before the system reported its session.
    @ObservationIgnored private var cancelledProfileID: UUID?

    /// `settings` applies Connect On Demand before a connect; nil leaves it alone.
    public init(store: ProfileStore, settings: SettingsModel?, pollInterval: Duration = .seconds(1)) {
        self.store = store
        self.settings = settings
        self.pollInterval = pollInterval
        store.addTransitionObserver { [weak self] transition in
            self?.statusChanged(transition)
        }
    }

    private var backend: any VPNBackend { store.backend }

    // MARK: - State

    /// The profile the status area is about: the one whose configuration is not
    /// disconnected, else the one being started, else the one used last.
    public var activeProfile: Profile? {
        if let id = store.activeProfileID { return store.profile(id) }
        if let pendingProfileID, let profile = store.profile(pendingProfileID) { return profile }
        return store.lastUsedProfile
    }

    public var state: ConnectionState {
        guard let id = store.activeProfileID else {
            return pendingProfileID == nil ? .notConnected : .connecting(.preparing)
        }
        switch store.status(of: id) {
        case .connecting:
            return .connecting(Self.connectingStep(tunnelStatus?.step) ?? lastStep)
        case .connected:
            switch tunnelStatus?.step {
            case .reconnecting, .paused: return .reconnecting
            default: return .connected
            }
        case .reasserting:
            return .reconnecting
        case .disconnecting:
            return .disconnecting
        case .disconnected, .invalid:
            return .notConnected
        }
    }

    /// The main button for the state; nil when there is none (while disconnecting, or with
    /// no profile to connect).
    public var primaryAction: ConnectionAction? {
        if state == .notConnected && activeProfile == nil { return nil }
        return Self.action(in: state)
    }

    /// The button of one profile, as its Profile screen shows it. Observed. For the profile
    /// whose configuration is active it is the main button for the state. For the profile
    /// being started while no other is active, or while another is still being stopped
    /// first, it is Cancel. For any other profile it is Connect, whatever the connection
    /// of another profile is doing.
    public func action(for id: UUID) -> ConnectionAction? {
        if id == store.activeProfileID { return Self.action(in: state) }
        if id == pendingProfileID { return .cancel }
        return .connect
    }

    private static func action(in state: ConnectionState) -> ConnectionAction? {
        switch state {
        case .notConnected: .connect
        case .connecting: .cancel
        case .connected, .reconnecting: .disconnect
        case .disconnecting: nil
        }
    }

    /// The Server row: the server the session reports, else the profile's.
    public var serverHost: String? {
        if state != .notConnected, let host = tunnelStatus?.serverHost { return host }
        return activeProfile?.serverHost
    }

    /// The rows shown while connected or reconnecting; nil otherwise.
    public var details: ConnectionDetails? {
        guard state == .connected || state == .reconnecting, let host = serverHost else { return nil }
        let status = tunnelStatus
        return ConnectionDetails(serverHost: host,
                                 connectedSince: status?.connectedSince ?? lastConnectedSince,
                                 tunnelAddressIPv4: status?.tunnelAddressIPv4,
                                 tunnelAddressIPv6: status?.tunnelAddressIPv6,
                                 bytesReceived: status?.bytesReceived ?? 0,
                                 bytesSent: status?.bytesSent ?? 0)
    }

    // MARK: - Actions

    /// Runs the main button's action.
    public func performPrimaryAction() async {
        switch primaryAction {
        case .connect: await connect()
        case .cancel, .disconnect: await disconnect()
        case nil: break
        }
    }

    /// Connects `id`, or the profile used last when nil, and makes it the profile used
    /// last, with no sign-in values: the extension reads the stored ones. Another active
    /// profile is disconnected first. Returns once the system has the start or refused it;
    /// the session's progress follows as status changes. For a profile that needs the Sign
    /// In screen (see `signInPrompt(forConnecting:)`) the session fails with
    /// `credentialsRequired` when a value is missing; use `connect(_:entry:)` instead.
    public func connect(_ id: UUID? = nil) async {
        guard let target = id ?? store.lastUsedID else { return }
        await start(target, signIn: nil)
    }

    // MARK: - Sign-in

    /// The Sign In screen to show before connecting `id` (the profile used last when nil),
    /// or nil when Connect can go ahead without it. Observed.
    public func signInPrompt(forConnecting id: UUID? = nil) -> SignInPrompt? {
        guard let target = id ?? store.lastUsedID, certificateFailure(target) == nil,
              let prompt = signInDetailsPrompt(for: target), prompt.isNeededAtConnect else { return nil }
        return prompt
    }

    /// The failure a start of `id` would end with because of its certificate's dates; nil
    /// when the certificate is valid now or its dates are unknown.
    private func certificateFailure(_ id: UUID) -> TunnelFailure.Reason? {
        store.profile(id)?.certificateValidity?.failureReason(at: store.now())
    }

    /// The Sign In screen for a profile's Sign-In Details, whatever is stored; nil for a
    /// profile that asks for nothing. Observed.
    public func signInDetailsPrompt(for id: UUID) -> SignInPrompt? {
        guard let profile = store.profile(id) else { return nil }
        return SignInPrompt.make(for: profile, stored: store.storedState(id), refusal: signInFailures[id])
    }

    /// Connects `id` with what the user typed on the Sign In screen. Returns false, and
    /// stores and starts nothing, when the entry leaves a needed field empty (see
    /// `SignInPrompt.missingFields(in:)`). Otherwise it stores the entry, forgets that the
    /// profile's last attempt was refused, and connects as `connect(_:)` does, with the
    /// typed values as the start's values; it returns true also when the profile was
    /// already connecting or connected, which the entry then does not change.
    ///
    /// Storing: the typed user name always. With Save Password on, the typed passwords; a
    /// password field left empty keeps the stored one, which the extension then reads.
    /// With it off (or not shown), the profile's stored passwords are removed; a saved one
    /// whose field was left empty is still used for this connect, in the start's values.
    /// The challenge answer is never stored. A failure of the secret store does not stop
    /// the connect.
    @discardableResult
    public func connect(_ id: UUID, entry: SignInEntry) async -> Bool {
        guard let prompt = signInDetailsPrompt(for: id) else {
            // Nothing to ask: an ordinary connect.
            guard store.profile(id) != nil else { return false }
            await connect(id)
            return true
        }
        guard prompt.isComplete(entry) else { return false }

        func typed(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        var values = SessionSignIn()
        if case .editable = prompt.userName { values.userName = typed(entry.userName) }
        if prompt.password != nil { values.password = typed(entry.password) }
        if prompt.staticChallenge != nil { values.staticChallengeResponse = typed(entry.staticChallengeResponse) }
        if prompt.privateKeyPassword != nil { values.privateKeyPassword = typed(entry.privateKeyPassword) }

        let stored = store.credentials(for: id)
        var kept = stored ?? StoredCredentials()
        if let userName = values.userName { kept.userName = userName }
        if prompt.showsSavePassword && entry.savePassword {
            if let password = values.password { kept.password = password }
            if let keyPassword = values.privateKeyPassword { kept.privateKeyPassword = keyPassword }
        } else {
            if prompt.password != nil && values.password == nil { values.password = typed(stored?.password) }
            if prompt.privateKeyPassword != nil && values.privateKeyPassword == nil {
                values.privateKeyPassword = typed(stored?.privateKeyPassword)
            }
            kept.password = nil
            kept.privateKeyPassword = nil
        }
        try? store.setCredentials(kept, for: id)
        signInFailures[id] = nil

        let hasValues = values.userName != nil || values.password != nil || values.staticChallengeResponse != nil
            || values.privateKeyPassword != nil
        await start(id, signIn: hasValues ? values : nil)
        return true
    }

    /// The failure reasons after which the next Connect asks.
    private static func asksAgain(after reason: TunnelFailure.Reason) -> Bool {
        switch reason {
        case .credentialsRejected, .privateKeyPasswordRejected, .credentialsRequired: true
        default: false
        }
    }

    private func remember(_ failure: TunnelFailure?, of id: UUID) {
        guard let failure, Self.asksAgain(after: failure.reason), store.profile(id) != nil else { return }
        signInFailures[id] = failure.reason
    }

    // MARK: - Starting

    private func start(_ target: UUID, signIn: SessionSignIn?) async {
        guard let handle = store.handle(for: target) else { return }
        generation += 1
        let attempt = generation
        failure = nil
        cancelledProfileID = nil
        pendingProfileID = target
        store.markUsed(target)

        if let other = store.activeProfileID, other != target {
            await store.stop(other)
        }
        await settings?.apply()
        guard proceed(attempt) else { return }

        switch store.status(of: target) {
        case .connecting, .connected, .reasserting:
            pendingProfileID = nil
            return
        case .disconnecting:
            await store.waitUntilInactive(target)
            guard proceed(attempt) else { return }
        case .disconnected, .invalid:
            break
        }
        if let reason = certificateFailure(target) {
            // The extension would end the session at once with this failure.
            pendingProfileID = nil
            failure = TunnelFailure(reason)
            return
        }
        do {
            try await backend.start(handle, signIn: signIn)
        } catch {
            let failure = FailureMapping.failure(fromStartError: error)
            remember(failure, of: target)
            if attempt == generation {
                pendingProfileID = nil
                if cancelledProfileID == target {
                    cancelledProfileID = nil
                } else {
                    self.failure = failure
                }
            }
        }
        // On success the profile stays pending until the system reports the session.
    }

    /// Whether attempt `attempt` goes on; clears the pending profile when it does not.
    private func proceed(_ attempt: Int) -> Bool {
        guard attempt == generation else { return false }
        guard let target = pendingProfileID, cancelledProfileID != target else {
            cancelledProfileID = nil
            return false
        }
        return true
    }

    /// Cancels an attempt or disconnects the active session. Not a failure.
    public func disconnect() async {
        if let pending = pendingProfileID {
            // The start may already be on its way; its session is stopped when it appears.
            cancelledProfileID = pending
            pendingProfileID = nil
        }
        guard let id = store.activeProfileID else { return }
        await store.stop(id)
    }

    // MARK: - Following the system

    private func statusChanged(_ transition: StatusTransition) {
        if !transition.old.isActive && transition.new.isActive {
            // A new session: ours or one started elsewhere.
            let id = transition.profileID
            if id == pendingProfileID {
                pendingProfileID = nil
            } else {
                generation += 1
            }
            failure = nil
            tunnelStatus = nil
            lastStep = .preparing
            lastConnectedSince = nil
            if id == cancelledProfileID {
                // Cancel was pressed while the start was on its way.
                cancelledProfileID = nil
                Task { [weak self] in await self?.store.stop(id) }
            }
        } else if transition.old.isActive && !transition.new.isActive {
            tunnelStatus = nil
            lastStep = .preparing
            lastConnectedSince = nil
            if !transition.wasStopRequested { fetchFailure(transition.handle, profileID: transition.profileID) }
        }
        if transition.new == .connected {
            // The sign-in worked: the next Connect need not ask.
            signInFailures[transition.profileID] = nil
        }
        updatePolling()
    }

    private func fetchFailure(_ handle: VPNConfigurationHandle, profileID: UUID) {
        let attempt = generation
        Task { [weak self] in
            guard let backend = self?.backend else { return }
            let error = await backend.lastDisconnectError(for: handle)
            guard let self else { return }
            let failure = FailureMapping.failure(fromDisconnectError: error)
            // Remembered also when a newer attempt has started meanwhile: it is about the
            // profile, not the attempt.
            remember(failure, of: profileID)
            guard attempt == generation else { return }
            self.failure = failure
        }
    }

    // MARK: - Polling

    /// The configuration whose status to ask for: the active one while it is connecting,
    /// connected or reconnecting.
    private var pollTarget: VPNConfigurationHandle? {
        guard let id = store.activeProfileID else { return nil }
        switch store.status(of: id) {
        case .connecting, .connected, .reasserting: return store.handle(for: id)
        default: return nil
        }
    }

    private func updatePolling() {
        let target = isVisible ? pollTarget : nil
        guard target != pollHandle else { return }
        pollHandle = target
        guard let target else {
            pollSlot.cancel()
            return
        }
        let interval = pollInterval
        pollSlot.replace(with: Task { [weak self] in
            while !Task.isCancelled {
                guard await self?.poll(target) == true else { return }
                try? await Task.sleep(for: interval)
            }
        })
    }

    /// Asks for the status once. False when polling should end.
    private func poll(_ handle: VPNConfigurationHandle) async -> Bool {
        let reply = await backend.sendMessage(TunnelRequest.status.encoded(), to: handle)
        guard !Task.isCancelled, pollHandle == handle else { return false }
        if let reply, case .status(let status)? = TunnelReply.decode(reply) {
            tunnelStatus = status
            if let step = Self.connectingStep(status.step) { lastStep = step }
            if let since = status.connectedSince { lastConnectedSince = since }
        }
        return true
    }

    private static func connectingStep(_ step: TunnelStatus.ConnectStep?) -> ConnectingStep? {
        switch step {
        case .preparing: .preparing
        case .resolving: .resolving
        case .contacting: .contacting
        case .authenticating: .authenticating
        default: nil
        }
    }

    // MARK: - Testing

    /// Polling is running. For tests.
    var isPolling: Bool { pollHandle != nil }
}
