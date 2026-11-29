// The session engine of the tunnel extension. The packet tunnel provider forwards its
// calls here and implements TunnelHost; the engine runs the VPN client, applies the
// network settings, pumps packets, tracks the state and answers the app's messages.
//
// Threads and queues:
// - One serial queue, `queue`, owns all state of the engine. It is also the client's
//   delegate queue, so every SessionClientDelegate method runs on it.
// - Public methods may be called from any thread; they continue on the queue and call
//   their completion handlers on it.
// - Host methods are called on the queue. The host's completion handlers may run on any
//   thread; the engine moves back to the queue before touching its state.
// - Timers (the first-connect timeout, the stop grace period) fire on the queue.
//
// Sign-in: the values a profile needs come from the start's SessionSignIn first and from
// the credentials stored for the profile second; the answer to a static challenge only
// from the start. A session that lacks one ends before a client is created. No value ever
// reaches the log or a failure's detail.
//
// Certificate: a session whose profile's client certificate is expired or not valid yet, by
// the dates stored with the profile and the engine's clock, ends before a client is
// created. A server would refuse it without telling the client, and the start would only
// time out.
//
// Timeouts: the core gets no connection timeout, so once connected it retries without
// limit and the tunnel stays up while it reconnects. Only the first connect is timed, by
// the engine.

import Bridge
import Foundation
import NetworkExtension
import Shared

public final class TunnelEngine: @unchecked Sendable {
    /// Seconds from the start of the session until the first connect must have succeeded;
    /// after that the start fails. Reconnects later in the session are not timed.
    public static let firstConnectTimeout: TimeInterval = 30
    /// The core's connection timeout: 0 makes it retry indefinitely (ClientAPI::Config).
    static let coreConnectionTimeout = 0
    /// Seconds a stop waits for the session to end before it completes anyway.
    public static let stopGracePeriod: TimeInterval = 10

    public let queue: DispatchQueue

    private enum Phase {
        case idle, starting, running, stopping, ended
    }

    // Fixed at initialisation.
    private weak var host: (any TunnelHost)?
    private let stopGracePeriod: TimeInterval
    private let firstConnectTimeout: TimeInterval
    private let pathObserver: (any NetworkPathObserving)?
    private let clientFactory: SessionClientFactory
    private let profileChecker: ProfileChecker
    private let now: () -> Date

    // Everything below is touched only on `queue`.
    private var phase = Phase.idle
    private var step = TunnelStatus.ConnectStep.preparing
    private var client: (any SessionClient)?
    private var profile: Profile?
    private var sessionID = UUID()
    private var sessionStart = Date()
    private var log = LogBuffer()
    private var snapshotURL: URL?
    private var startCompletion: (@Sendable ((any Error)?) -> Void)?
    private var stopCompletions: [@Sendable () -> Void] = []
    private var stopDeadline: DispatchWorkItem?
    private var connectDeadline: DispatchWorkItem?
    /// The first-connect timeout fired and stopped the client.
    private var timedOut = false
    /// The first failure of the session; it wins over later ones.
    private var failure: TunnelFailure?
    private var context = FailureContext()
    private var connectedSince: Date?
    private var hasBeenConnected = false
    private var reasserting = false
    private var handshakeLogged = false
    private var appliedConfiguration: TunnelNetworkConfiguration?
    private var blockedFamilies = BlockedFamilies()
    private var readLoopActive = false
    private var readPending = false
    private var pausedForNetwork = false
    private var pausedForSleep = false
    private var lastPath: NetworkPathState?
    private var finalStatistics = SessionStatistics()

    /// `pathObserver` reports network changes; nil disables the reaction to them.
    public convenience init(host: any TunnelHost, pathObserver: (any NetworkPathObserving)? = SystemPathObserver()) {
        self.init(host: host, pathObserver: pathObserver, clientFactory: BridgeSessionClient.factory,
                  profileChecker: BridgeProfileChecker.check)
    }

    init(host: any TunnelHost,
         pathObserver: (any NetworkPathObserving)?,
         clientFactory: @escaping SessionClientFactory,
         profileChecker: @escaping ProfileChecker,
         stopGracePeriod: TimeInterval = TunnelEngine.stopGracePeriod,
         firstConnectTimeout: TimeInterval = TunnelEngine.firstConnectTimeout,
         now: @escaping () -> Date = Date.init,
         queue: DispatchQueue = DispatchQueue(label: "tunnel.engine")) {
        self.host = host
        self.stopGracePeriod = stopGracePeriod
        self.firstConnectTimeout = firstConnectTimeout
        self.pathObserver = pathObserver
        self.clientFactory = clientFactory
        self.profileChecker = profileChecker
        self.now = now
        self.queue = queue
    }

    // MARK: - Start

    /// Starts the session. `completion` is called once: without an error when the core
    /// reports it is connected, or with a TunnelFailure.
    /// - Parameters:
    ///   - providerConfiguration: the VPN configuration's provider configuration, which
    ///     holds the Profile.
    ///   - secretStore: holds the profile text under the profile's secret key, and the
    ///     profile's StoredCredentials under its credentials key.
    ///   - signIn: the sign-in values the app gave for this connect; nil for a start from
    ///     outside the app.
    ///   - guiVersion: the app's name and version, sent to the server as IV_GUI_VER.
    ///   - logSnapshotURL: where the log is written when the session ends; nil for none.
    public func start(providerConfiguration: [String: Any]?,
                      secretStore: any SecretStore,
                      signIn: SessionSignIn?,
                      guiVersion: String?,
                      logSnapshotURL: URL?,
                      completion: @escaping @Sendable ((any Error)?) -> Void) {
        // The dictionary is not Sendable; read it before moving to the queue.
        let decoded: Result<Profile, TunnelFailure>
        do {
            decoded = .success(try Profile(providerConfiguration: providerConfiguration ?? [:]))
        } catch {
            decoded = .failure(TunnelFailure(.profileInvalid, detail: "provider configuration: \(error)"))
        }
        queue.async { [self] in
            startOnQueue(decoded, secretStore: secretStore, signIn: signIn, guiVersion: guiVersion,
                         logSnapshotURL: logSnapshotURL, completion: completion)
        }
    }

    private func startOnQueue(_ decoded: Result<Profile, TunnelFailure>,
                              secretStore: any SecretStore,
                              signIn: SessionSignIn?,
                              guiVersion: String?,
                              logSnapshotURL: URL?,
                              completion: @escaping @Sendable ((any Error)?) -> Void) {
        guard phase == .idle else {
            completion(TunnelFailure(.other, detail: "the session was already started"))
            return
        }
        phase = .starting
        sessionID = UUID()
        sessionStart = Date()
        snapshotURL = logSnapshotURL
        startCompletion = completion

        let profile: Profile
        switch decoded {
        case .success(let value): profile = value
        case .failure(let failure): return endBeforeConnecting(failure)
        }
        self.profile = profile

        if let validity = profile.certificateValidity, let reason = validity.failureReason(at: now()) {
            append(.event, reason == .clientCertificateExpired
                ? "The client certificate has expired" : "The client certificate is not valid yet")
            let detail = "certificate valid from \(validity.notBefore.ISO8601Format()) to \(validity.notAfter.ISO8601Format())"
            return endBeforeConnecting(TunnelFailure(reason, detail: detail))
        }

        let text: String
        do {
            guard let data = try secretStore.data(for: profile.secretKey) else {
                return endBeforeConnecting(TunnelFailure(.profileNotFound))
            }
            guard let value = String(data: data, encoding: .utf8) else {
                return endBeforeConnecting(TunnelFailure(.profileInvalid, detail: "the profile text is not UTF-8"))
            }
            text = value
        } catch {
            return endBeforeConnecting(TunnelFailure(.profileNotFound, detail: "secret store: \(error)"))
        }

        let needs: SignInNeeds
        switch profileChecker(text) {
        case .usable(let value): needs = value
        case .invalid(let message): return endBeforeConnecting(TunnelFailure(.profileInvalid, detail: message))
        }

        let directives = ProfileDirectives.scan(text)
        let configuration = TunnelConfiguration(profile: directives.coreText(for: text))
        if !directives.ignoredDirectives.isEmpty {
            append(.detail, "Profile lines that do not apply here are ignored: "
                + directives.ignoredDirectives.joined(separator: ", "))
        }
        let missing = applySignIn(needs, signIn: signIn, profile: profile, secretStore: secretStore, to: configuration)
        if !missing.isEmpty {
            append(.event, "Sign-in values missing")
            return endBeforeConnecting(TunnelFailure(.credentialsRequired,
                                                     detail: "missing \(missing.joined(separator: ", "))"))
        }
        context.sentCredentials = needs.userNameAndPassword

        configuration.guiVersion = guiVersion
        configuration.hardwareAddressOverride = profile.deviceIdentifier
        configuration.connectionTimeout = Self.coreConnectionTimeout
        // Receive only: what a server compresses is decompressed, what the app sends never is.
        // Without it a server that pushes compression fails the session right after connecting.
        configuration.compressionMode = .asymmetric
        // AES-CBC only for a profile that names it. A profile that names no cipher would connect
        // to a CBC-only server without the digest it uses (it is not pushed) and carry no traffic.
        configuration.allowNonPreferredDataCiphers = directives.namesCBCCipher
        if directives.namesCBCCipher {
            append(.detail, "The profile names an AES-CBC cipher, so AES-CBC is offered to the server")
        }

        let host = profile.serverHost.contains(":") ? "[\(profile.serverHost)]" : profile.serverHost
        append(.event, "Connecting to \(host):\(profile.serverPort) (\(profile.transportProtocol))")

        let client = clientFactory(configuration, self, queue)
        self.client = client
        pathObserver?.start(queue: queue) { [weak self] state in
            self?.pathChanged(state)
        }
        let deadline = DispatchWorkItem { [weak self] in
            self?.firstConnectTimedOut()
        }
        connectDeadline = deadline
        queue.asyncAfter(deadline: .now() + firstConnectTimeout, execute: deadline)
        client.connect()
    }

    /// Puts the sign-in values the profile needs into `configuration` and returns the kinds
    /// of value that are missing, such as "password"; never a value. A value that is empty
    /// counts as missing, since the core cannot use it.
    private func applySignIn(_ needs: SignInNeeds, signIn: SessionSignIn?, profile: Profile,
                             secretStore: any SecretStore, to configuration: TunnelConfiguration) -> [String] {
        guard needs.userNameAndPassword || needs.privateKeyPassword else { return [] }
        var storedRead = false
        var storedValue: StoredCredentials?
        // Read only when the start lacks a value the store may have.
        func stored() -> StoredCredentials? {
            if !storedRead {
                storedRead = true
                storedValue = readStoredCredentials(profile: profile, secretStore: secretStore)
            }
            return storedValue
        }
        func value(_ given: String?, _ fromStore: (StoredCredentials) -> String?) -> String? {
            if let given, !given.isEmpty { return given }
            if let kept = stored().flatMap(fromStore), !kept.isEmpty { return kept }
            return nil
        }

        var missing: [String] = []
        if needs.userNameAndPassword {
            // A locked user name is passed as it is: the core would otherwise take the file
            // name of `auth-user-pass name` for it.
            if let locked = needs.lockedUserName, !locked.isEmpty {
                configuration.username = locked
            } else if let userName = value(signIn?.userName, \.userName) {
                configuration.username = userName
            } else {
                missing.append("user name")
            }
            if let password = value(signIn?.password, \.password) {
                configuration.password = password
            } else {
                missing.append("password")
            }
            if needs.staticChallenge {
                // The answer is never stored; it comes with the start or not at all.
                if let response = signIn?.staticChallengeResponse, !response.isEmpty {
                    configuration.staticChallengeResponse = response
                } else {
                    missing.append("challenge answer")
                }
            }
        }
        if needs.privateKeyPassword {
            if let keyPassword = value(signIn?.privateKeyPassword, \.privateKeyPassword) {
                configuration.privateKeyPassword = keyPassword
            } else {
                missing.append("private key password")
            }
        }
        return missing
    }

    /// The credentials stored for the profile; nil when there are none or they cannot be
    /// read, which the log notes without any value.
    private func readStoredCredentials(profile: Profile, secretStore: any SecretStore) -> StoredCredentials? {
        let data: Data
        do {
            guard let value = try secretStore.data(for: profile.credentialsKey) else { return nil }
            data = value
        } catch {
            append(.detail, "Cannot read the stored credentials: \(error.localizedDescription)")
            return nil
        }
        guard let credentials = StoredCredentials.decode(data) else {
            append(.detail, "The stored credentials cannot be read")
            return nil
        }
        return credentials
    }

    /// The first connect took too long: record why, stop the client and complete the start
    /// with the failure once the session has ended.
    private func firstConnectTimedOut() {
        connectDeadline = nil
        guard phase == .starting, !hasBeenConnected else { return }
        let timeout = EventMapping.timeoutFailure(context: context, seconds: firstConnectTimeout)
        record(timeout)
        if let line = EventMapping.logLine(for: timeout.reason) { append(.event, line) }
        append(.detail, "No connection after \(Int(firstConnectTimeout)) s; stopping")
        timedOut = true
        beginStop(announce: false)
    }

    /// Ends a session that failed before a client was created.
    private func endBeforeConnecting(_ failure: TunnelFailure) {
        self.failure = failure
        append(.event, "Cannot start")
        if let detail = failure.detail { append(.detail, "Cannot start: \(detail)") }
        endSession(failure: failure, stopped: false)
    }

    // MARK: - Stop

    /// Stops the session and calls `completion` when it has ended and the log snapshot is
    /// written. Safe in every state and more than once.
    public func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            switch phase {
            case .idle, .ended:
                completion()
            case .stopping:
                stopCompletions.append(completion)
            case .starting, .running:
                stopCompletions.append(completion)
                beginStop(announce: true)
            }
        }
    }

    /// Stops the client and arms the grace period. The session's end completes the rest.
    private func beginStop(announce: Bool) {
        phase = .stopping
        connectDeadline?.cancel()
        connectDeadline = nil
        if announce { append(.event, "Disconnecting") }
        setReasserting(false)
        client?.stop()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, phase == .stopping else { return }
            append(.detail, "The session did not end in time; stopping anyway")
            endSession(failure: timedOut ? failure : nil, stopped: true)
        }
        stopDeadline = deadline
        queue.asyncAfter(deadline: .now() + stopGracePeriod, execute: deadline)
    }

    // MARK: - Sleep and wake

    /// Pauses the client for the device's sleep, then calls `completion`.
    public func sleep(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if isActive && !pausedForSleep {
                pausedForSleep = true
                if !pausedForNetwork { client?.pause(reason: "sleep") }
            }
            completion()
        }
    }

    /// Resumes the client after the device's sleep.
    public func wake() {
        queue.async { [self] in
            guard pausedForSleep else { return }
            pausedForSleep = false
            if isActive && !pausedForNetwork { client?.resume() }
        }
    }

    private var isActive: Bool { phase == .starting || phase == .running }

    // MARK: - Network path

    private func pathChanged(_ state: NetworkPathState) {
        guard isActive else { return }
        let previous = lastPath
        lastPath = state
        context.networkUsable = state.isUsable
        // Before the first connection the connection timeout decides; a missing network
        // then shows as networkUnavailable.
        guard phase == .running else { return }

        if !state.isUsable {
            guard !pausedForNetwork else { return }
            pausedForNetwork = true
            append(.event, "Network unavailable")
            if !pausedForSleep { client?.pause(reason: "network unavailable") }
            return
        }
        if pausedForNetwork {
            pausedForNetwork = false
            append(.event, "Network available")
            if !pausedForSleep { client?.resume() }
            return
        }
        if let old = previous?.interfaceName, let new = state.interfaceName, old != new,
           step == .connected, !pausedForSleep {
            append(.event, "Network changed, reconnecting")
            client?.reconnect(afterSeconds: 0)
        }
    }

    // MARK: - App messages

    /// Answers a message of the app (TunnelRequest). The reply is nil for a message that
    /// cannot be read.
    public func handleAppMessage(_ data: Data, completion: @escaping @Sendable (Data?) -> Void) {
        queue.async { [self] in
            switch TunnelRequest.decode(data) {
            case nil:
                completion(nil)
            case .unsupported:
                completion(TunnelReply.unsupported(supportedVersion: tunnelMessageVersion).encoded())
            case .request(.status):
                completion(TunnelReply.status(currentStatus()).encoded())
            case .request(.log(let after)):
                completion(TunnelReply.log(logPage(after: after)).encoded())
            }
        }
    }

    private func currentStatus() -> TunnelStatus {
        let statusPhase: TunnelStatus.Phase
        switch phase {
        case .idle, .starting: statusPhase = .starting
        case .running: statusPhase = .running
        case .stopping: statusPhase = .stopping
        case .ended: statusPhase = .ended
        }
        let info = client?.connectionInfo
        let statistics = client?.statistics ?? finalStatistics
        func nonEmpty(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        let addresses = appliedConfiguration?.addresses ?? []
        return TunnelStatus(
            phase: statusPhase,
            step: step,
            connectedSince: step == .connected ? connectedSince : nil,
            serverHost: nonEmpty(info?.serverHost) ?? nonEmpty(profile?.serverHost),
            tunnelAddressIPv4: nonEmpty(info?.tunnelAddressIPv4) ?? addresses.first { !$0.isIPv6 }?.address,
            tunnelAddressIPv6: nonEmpty(info?.tunnelAddressIPv6) ?? addresses.first { $0.isIPv6 }?.address,
            bytesReceived: statistics.bytesIn,
            bytesSent: statistics.bytesOut,
            lastFailure: failure)
    }

    private func logPage(after sequence: UInt64) -> LogPage {
        let (entries, hasMore) = log.entries(after: sequence, limit: LogPage.maximumEntries)
        return LogPage(sessionID: sessionID,
                       sessionStart: sessionStart,
                       entries: entries,
                       hasMore: hasMore,
                       nextAfter: entries.last?.sequence ?? sequence,
                       oldestSequence: log.oldestSequence ?? 0)
    }

    // MARK: - Packets

    private func startPacketLoop() {
        readLoopActive = true
        if !readPending { readNextPackets() }
    }

    private func readNextPackets() {
        guard let host else { return }
        readPending = true
        host.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            queue.async { self.packetsRead(packets, protocols: protocols) }
        }
    }

    private func packetsRead(_ packets: [Data], protocols: [NSNumber]) {
        readPending = false
        guard readLoopActive, let client else { return }
        if blockedFamilies.isEmpty {
            client.writePackets(packets, protocols: protocols)
        } else {
            var kept: [Data] = []
            var keptProtocols: [NSNumber] = []
            for (packet, family) in zip(packets, protocols) {
                let value = family.int32Value
                if (value == AF_INET && blockedFamilies.ipv4) || (value == AF_INET6 && blockedFamilies.ipv6) { continue }
                kept.append(packet)
                keptProtocols.append(family)
            }
            if !kept.isEmpty { client.writePackets(kept, protocols: keptProtocols) }
        }
        readNextPackets()
    }

    // MARK: - Helpers

    private func append(_ kind: LogEntry.Kind, _ text: String) {
        log.append(kind, text)
    }

    private func setReasserting(_ value: Bool) {
        guard reasserting != value else { return }
        reasserting = value
        host?.setReasserting(value)
    }

    private func record(_ failure: TunnelFailure) {
        if self.failure == nil { self.failure = failure }
    }

    /// Ends the session: writes the snapshot, then completes the start, cancels the
    /// tunnel or completes the stops, as the case may be.
    private func endSession(failure: TunnelFailure?, stopped: Bool) {
        guard phase != .ended else { return }
        phase = .ended
        step = .disconnected
        readLoopActive = false
        stopDeadline?.cancel()
        stopDeadline = nil
        connectDeadline?.cancel()
        connectDeadline = nil
        pathObserver?.stop()
        if let client { finalStatistics = client.statistics }
        client = nil
        setReasserting(false)

        writeSnapshot()

        if let start = startCompletion {
            startCompletion = nil
            start(failure ?? TunnelFailure(.cancelled))
        } else if !stopped {
            host?.cancelTunnel(with: failure ?? TunnelFailure(.other, detail: "the session ended"))
        }
        let completions = stopCompletions
        stopCompletions = []
        completions.forEach { $0() }
    }

    private func writeSnapshot() {
        guard let snapshotURL else { return }
        let snapshot = LogSnapshot(profileName: profile?.name ?? "", sessionStart: sessionStart, entries: log.entries)
        do {
            try snapshot.write(to: snapshotURL)
        } catch {
            append(.detail, "Cannot write the log snapshot: \(error.localizedDescription)")
        }
    }

    // MARK: - Testing

    /// Runs `body` on the queue and returns its result. For tests.
    func onQueue<T>(_ body: () -> T) -> T {
        queue.sync(execute: body)
    }

    var logEntries: [LogEntry] { onQueue { log.entries } }
}

// MARK: - SessionClientDelegate (on the queue)

extension TunnelEngine: SessionClientDelegate {
    public func sessionClient(didReceive event: CoreEvent) {
        guard phase != .ended else { return }
        append(.detail, event.info.isEmpty ? "Event \(event.name)" : "Event \(event.name): \(event.info)")
        if EventMapping.isProgress(event.name) { context.madeProgress = true }
        switch event.name {
        case "WAIT", "WAIT_PROXY", "CONNECTING":
            context.resolveFailed = false
        case "TRANSPORT_ERROR":
            if EventMapping.isResolveError(event.info) { context.resolveFailed = true }
        default:
            break
        }

        if var next = EventMapping.step(for: event.name) {
            // Once connected, the steps of a new attempt all show as reconnecting.
            if hasBeenConnected && [.resolving, .contacting, .authenticating].contains(next) { next = .reconnecting }
            step = next
        } else if event.isError && !event.isFatal {
            // A non-fatal error makes the core reconnect after a short wait.
            step = .reconnecting
        }
        if let line = EventMapping.logLine(for: event, context: context) { append(.event, line) }

        switch event.name {
        case "CONNECTED":
            connectDeadline?.cancel()
            connectDeadline = nil
            connectedSince = Date()
            hasBeenConnected = true
            setReasserting(false)
            if phase == .starting, let start = startCompletion {
                phase = .running
                startCompletion = nil
                start(nil)
            }
        case "RECONNECTING":
            handshakeLogged = false
            if hasBeenConnected && phase == .running { setReasserting(true) }
        case "PAUSE":
            if hasBeenConnected && phase == .running { setReasserting(true) }
        default:
            if event.isError && !event.isFatal && hasBeenConnected && phase == .running { setReasserting(true) }
        }

        if event.isFatal {
            // The session ends because of this event; the first-connect timeout has no
            // more to say.
            connectDeadline?.cancel()
            connectDeadline = nil
            record(EventMapping.failure(forFatal: event, context: context))
        }
    }

    public func sessionClient(establishWith configuration: TunnelNetworkConfiguration,
                              completion: @escaping @Sendable (Bool) -> Void) {
        guard isActive, let host else {
            completion(false)
            return
        }
        let mapped: MappedNetworkSettings
        switch NetworkSettingsMapper.map(configuration) {
        case .failure(let failure):
            record(failure)
            if let detail = failure.detail { append(.detail, "Cannot set up the tunnel: \(detail)") }
            completion(false)
            return
        case .success(let value):
            mapped = value
        }
        mapped.notes.forEach { append(.detail, $0) }

        // A reconnect that brings the same settings keeps the applied ones, so the
        // system's network does not change under running connections.
        if configuration == appliedConfiguration {
            completion(true)
            startPacketLoop()
            return
        }
        let blocked = mapped.blockedFamilies
        host.applyNetworkSettings(mapped.settings) { [weak self] error in
            guard let self else {
                completion(false)
                return
            }
            queue.async {
                self.settingsApplied(configuration, blocked: blocked, error: error, completion: completion)
            }
        }
    }

    private func settingsApplied(_ configuration: TunnelNetworkConfiguration, blocked: BlockedFamilies,
                                 error: (any Error)?, completion: @Sendable (Bool) -> Void) {
        guard isActive else {
            completion(false)
            return
        }
        if let error {
            record(TunnelFailure(.unsupportedServerConfiguration, detail: "network settings refused: \(error.localizedDescription)"))
            append(.detail, "The system refused the network settings: \(error.localizedDescription)")
            completion(false)
            return
        }
        appliedConfiguration = configuration
        blockedFamilies = blocked
        let addresses = configuration.addresses.map(\.address).joined(separator: ", ")
        append(.event, "Tunnel address \(addresses)")
        completion(true)
        startPacketLoop()
    }

    public func sessionClient(didReceivePackets packets: [Data], protocols: [NSNumber]) {
        guard phase != .ended else { return }
        host?.writePackets(packets, protocols: protocols)
    }

    public func sessionClient(didLog message: String) {
        guard phase != .ended else { return }
        append(.detail, message)
        if !handshakeLogged, let summary = EventMapping.handshakeSummary(fromLog: message) {
            handshakeLogged = true
            append(.event, summary)
        }
    }

    public func sessionClient(didTearDownDisconnecting disconnecting: Bool) {
        // Before a reconnect the read loop keeps running; the client drops what arrives
        // while no tunnel is established.
        if disconnecting { readLoopActive = false }
    }

    public func sessionClient(didFinishWith end: SessionEnd) {
        guard phase != .ended else { return }
        let stopped = phase == .stopping
        var result = failure
        if result == nil && end.isError {
            result = EventMapping.failure(forSessionEndLabel: end.label, message: end.message, context: context)
            if let reason = result?.reason, let line = EventMapping.logLine(forSessionEnd: reason) { append(.event, line) }
        }
        if result == nil && !stopped {
            result = TunnelFailure(.other, detail: "the session ended")
        }
        if let result, !stopped {
            record(result)
            append(.detail, "Session ended: \(result.detail ?? "\(result.reason)")")
        }
        // After the first-connect timeout the stop was the engine's own: the start fails
        // with the recorded timeout (or an earlier failure).
        endSession(failure: stopped ? (timedOut ? failure : nil) : result, stopped: stopped)
    }
}
