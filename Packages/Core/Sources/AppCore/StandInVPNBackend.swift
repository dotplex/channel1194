// A stand-in for the system's VPN configurations and the tunnel extension, for the
// simulator (which cannot run a network extension), previews and tests. Configurations are
// kept in UserDefaults. A session walks through the steps the real extension reports,
// answers the same provider messages with the same encoding, keeps a log with lines like
// the real ones and writes a log snapshot when it ends. Nothing leaves the device: the
// addresses are documentation addresses (RFC 5737, RFC 3849).
//
// A server host ending in ".invalid" fails while connecting with serverNotResolved, the
// way the system reports it: the status returns to disconnected and the failure becomes
// the last disconnect error. A server host ending in ".silent" never answers: the attempt
// fails with serverTimeout after the contacting step, at once rather than after the
// engine's timeout.
//
// A provider configuration with a value the system does not store (see
// Profile.isStorable(providerConfiguration:)) is treated as tvOS treats it: saved without an
// error, loaded back without its provider configuration. The save then fails as
// SystemVPNBackend's does when it checks what came back: a new configuration is not kept, an
// existing one stays, without its provider configuration.
//
// A profile whose client certificate is expired or not valid yet, by the dates stored with
// it and the stand-in's clock, ends at once with the engine's failure for it.
//
// Sign-in follows the session engine's rules: each value the profile needs comes from the
// start's values first and from the credentials stored for the profile second; the answer
// to a static challenge only from the start; an empty value counts as missing; a fixed user
// name is used as it is. A start with a value missing ends at once with
// credentialsRequired. Fixed values stand for wrong ones: a sign-in password equal to
// `rejectedPassword` or a challenge answer equal to `rejectedChallengeResponse` fails at the
// authenticating step with credentialsRejected; a private-key password equal to
// `rejectedPrivateKeyPassword` fails while preparing with privateKeyPasswordRejected. No
// value ever reaches the log.
//
// Compiled only for the simulator and for macOS (the tests); a build for a device has none
// of it.

#if targetEnvironment(simulator) || os(macOS)
import Foundation
import NetworkExtension
import Shared

@MainActor
public final class StandInVPNBackend: VPNBackend {
    /// How sessions move from step to step.
    public enum Timing: Sendable, Equatable {
        /// Each connecting step takes `step`; a stop takes `stop`.
        case automatic(step: Duration, stop: Duration)
        /// Steps happen only on `advance()`. For tests and previews that show one state.
        case manual

        /// About two seconds from start to connected, as on a quick real connection.
        public static let standard = Timing.automatic(step: .milliseconds(450), stop: .milliseconds(300))
    }

    /// When a connected session drops into reconnecting by itself, and for how long.
    public struct AutomaticReconnect: Sendable, Equatable {
        public var after: Duration
        public var duration: Duration

        public init(after: Duration, duration: Duration) {
            self.after = after
            self.duration = duration
        }
    }

    public static let tunnelAddressIPv4 = "192.0.2.10"
    public static let tunnelAddressIPv6 = "2001:db8::10"
    /// Server hosts with this suffix cannot be resolved.
    public static let failingHostSuffix = ".invalid"
    /// Server hosts with this suffix do not answer.
    public static let silentHostSuffix = ".silent"
    /// The sign-in password the server rejects.
    public static let rejectedPassword = "wrong"
    /// The challenge answer the server rejects.
    public static let rejectedChallengeResponse = "000000"
    /// The private-key password that does not decrypt the key.
    public static let rejectedPrivateKeyPassword = "wrong"
    /// The UserDefaults key of the stored configurations.
    public static let storageKey = "StandInVPNConfigurations"

    // Test and preview controls.

    /// The next load, save, remove or start throws this error, once.
    public var nextLoadError: (any Error)?
    public var nextSaveError: (any Error)?
    public var nextRemoveError: (any Error)?
    public var nextStartError: (any Error)?
    /// Each session, once connected for the first time, reconnects after `after` and is
    /// connected again `duration` later, once. Needs automatic timing.
    public var automaticReconnect: AutomaticReconnect?
    /// Each session writes this many extra lines to its log when it first connects, numbered
    /// from 1, to fill the Log screen.
    public var extraLogLines = 0
    /// Provider messages received so far.
    public private(set) var messageCount = 0
    /// What a save writes as the provider configuration of a profile. Tests replace it to
    /// write values the system does not store.
    var providerConfigurationForSave: (Profile) -> [String: Any] = { $0.providerConfiguration }

    /// Where the sign-in values of a start came from. Holds no value.
    public struct SignInUse: Sendable, Equatable {
        /// Values that came with the start.
        public var fromStart: Set<SignInField> = []
        /// Values read from the credentials stored for the profile.
        public var fromStore: Set<SignInField> = []
        /// Values the profile needs that were found nowhere.
        public var missing: Set<SignInField> = []

        public init(fromStart: Set<SignInField> = [], fromStore: Set<SignInField> = [],
                    missing: Set<SignInField> = []) {
            self.fromStart = fromStart
            self.fromStore = fromStore
            self.missing = missing
        }
    }

    /// The outcome of a session's sign-in, decided at its start.
    private enum SignInOutcome {
        case accepted
        case credentialsRejected
        case privateKeyPasswordRejected
    }

    private struct Record {
        var handle: VPNConfigurationHandle
        var providerConfiguration: [String: Any]
        var isOnDemandEnabled: Bool
    }

    private struct Session {
        let id = UUID()
        let profile: Profile
        let start: Date
        var phase = TunnelStatus.Phase.starting
        var step = TunnelStatus.ConnectStep.preparing
        var connectedSince: Date?
        var countersStart: Date?
        var hasReconnectedByItself = false
        var signInOutcome = SignInOutcome.accepted
        var log = LogBuffer()
    }

    private let defaults: UserDefaults
    private let snapshotURL: URL?
    private let secretStore: (any SecretStore)?
    private let timing: Timing
    private let now: @MainActor () -> Date
    private let broadcaster = EventBroadcaster()
    private var records: [Record]
    private var statuses: [VPNConfigurationHandle: VPNConnectionStatus] = [:]
    private var sessions: [VPNConfigurationHandle: Session] = [:]
    private var lastErrors: [VPNConfigurationHandle: NSError] = [:]
    private var timers: [VPNConfigurationHandle: TaskSlot] = [:]
    private var signInUses: [VPNConfigurationHandle: SignInUse] = [:]
    private var signInValues: [VPNConfigurationHandle: SessionSignIn] = [:]

    /// - Parameters:
    ///   - defaults: where the configurations are kept.
    ///   - snapshotURL: where a session's log is written when it ends; nil for nowhere.
    ///   - secretStore: holds the credentials stored for the profiles, read at each start
    ///     as the extension reads them; nil for none.
    ///   - timing: how sessions move from step to step.
    ///   - now: the clock, for the session's dates and the byte counters.
    public init(defaults: UserDefaults, snapshotURL: URL?, secretStore: (any SecretStore)? = nil,
                timing: Timing = .standard, now: @escaping @MainActor () -> Date = { Date() }) {
        self.defaults = defaults
        self.snapshotURL = snapshotURL
        self.secretStore = secretStore
        self.timing = timing
        self.now = now
        let stored = defaults.array(forKey: Self.storageKey) as? [[String: Any]] ?? []
        records = stored.compactMap { item in
            guard let handle = item["handle"] as? String,
                  let configuration = item["configuration"] as? [String: Any] else { return nil }
            return Record(handle: VPNConfigurationHandle(handle), providerConfiguration: configuration,
                          isOnDemandEnabled: item["onDemand"] as? Bool ?? false)
        }
    }

    // MARK: - VPNBackend

    public func loadConfigurations() async throws -> [VPNConfiguration] {
        if let error = nextLoadError {
            nextLoadError = nil
            throw error
        }
        return records.map { record in
            VPNConfiguration(handle: record.handle, providerConfiguration: record.providerConfiguration,
                             status: status(of: record.handle), isOnDemandEnabled: record.isOnDemandEnabled)
        }
    }

    public func save(_ profile: Profile, handle: VPNConfigurationHandle?) async throws -> VPNConfigurationHandle {
        if let error = nextSaveError {
            nextSaveError = nil
            throw error
        }
        let written = providerConfigurationForSave(profile)
        guard Profile.isStorable(providerConfiguration: written) else {
            // The system would load the configuration back empty, without the profile id: a
            // new configuration is removed again, an existing one stays empty.
            if let handle, let index = records.firstIndex(where: { $0.handle == handle }) {
                records[index].providerConfiguration = [:]
                persist()
            }
            throw Self.notSaved
        }
        let newHandle = VPNConfigurationHandle(profile.id.uuidString)
        var onDemand = false
        if let handle, let index = records.firstIndex(where: { $0.handle == handle }) {
            onDemand = records[index].isOnDemandEnabled
            records.remove(at: index)
        }
        if let index = records.firstIndex(where: { $0.handle == newHandle }) {
            records[index].providerConfiguration = written
        } else {
            records.append(Record(handle: newHandle, providerConfiguration: written,
                                  isOnDemandEnabled: onDemand))
        }
        persist()
        return newHandle
    }

    public func remove(_ handle: VPNConfigurationHandle) async throws {
        if let error = nextRemoveError {
            nextRemoveError = nil
            throw error
        }
        guard let index = records.firstIndex(where: { $0.handle == handle }) else { throw Self.notFound }
        if sessions[handle] != nil { finish(handle, failure: nil) }
        records.remove(at: index)
        statuses[handle] = nil
        lastErrors[handle] = nil
        persist()
    }

    public func setOnDemand(_ enabled: Bool, for handle: VPNConfigurationHandle) async throws {
        guard let index = records.firstIndex(where: { $0.handle == handle }) else { throw Self.notFound }
        records[index].isOnDemandEnabled = enabled
        persist()
        // A connect rule that matches every network starts the session right away.
        // A start by the system carries no sign-in values.
        if enabled && sessions[handle] == nil { beginSession(handle, signIn: nil) }
    }

    public func start(_ handle: VPNConfigurationHandle, signIn: SessionSignIn?) async throws {
        if let error = nextStartError {
            nextStartError = nil
            throw error
        }
        guard records.contains(where: { $0.handle == handle }) else { throw Self.notFound }
        if sessions[handle] != nil { return }
        beginSession(handle, signIn: signIn)
    }

    public func stop(_ handle: VPNConfigurationHandle) {
        beginStop(handle)
    }

    public func events() -> AsyncStream<VPNBackendEvent> {
        broadcaster.stream()
    }

    public func sendMessage(_ data: Data, to handle: VPNConfigurationHandle) async -> Data? {
        messageCount += 1
        guard let session = sessions[handle] else { return nil }
        switch TunnelRequest.decode(data) {
        case nil:
            return nil
        case .unsupported:
            return TunnelReply.unsupported(supportedVersion: tunnelMessageVersion).encoded()
        case .request(.status):
            return TunnelReply.status(tunnelStatus(of: session)).encoded()
        case .request(.log(let after)):
            let (entries, hasMore) = session.log.entries(after: after, limit: LogPage.maximumEntries)
            let page = LogPage(sessionID: session.id, sessionStart: session.start, entries: entries, hasMore: hasMore,
                               nextAfter: entries.last?.sequence ?? after,
                               oldestSequence: session.log.oldestSequence ?? 0)
            return TunnelReply.log(page).encoded()
        }
    }

    public func lastDisconnectError(for handle: VPNConfigurationHandle) async -> (any Error)? {
        lastErrors[handle]
    }

    // MARK: - Controls for tests and previews

    /// The number of open event streams.
    public var openStreamCount: Int { broadcaster.count }

    /// The status of a configuration.
    public func status(of handle: VPNConfigurationHandle) -> VPNConnectionStatus {
        statuses[handle] ?? (records.contains { $0.handle == handle } ? .disconnected : .invalid)
    }

    /// Moves every session one step on: connecting steps, a reconnect, a stop.
    public func advance() {
        for handle in Array(sessions.keys) { step(handle, expected: nil) }
    }

    /// Ends the session of `handle` with a failure, as the extension would.
    public func fail(_ handle: VPNConfigurationHandle, with reason: TunnelFailure.Reason, detail: String? = nil) {
        guard sessions[handle] != nil else { return }
        append(handle, .event, Self.logLine(for: reason))
        finish(handle, failure: TunnelFailure(reason, detail: detail))
    }

    /// Where the sign-in values of the last start of `handle` came from; nil before the
    /// first start, or when its configuration could not be read.
    public func lastSignInUse(of handle: VPNConfigurationHandle) -> SignInUse? {
        signInUses[handle]
    }

    /// The sign-in values the last start of `handle` used, wherever they came from. For
    /// tests only; nothing else may read them.
    func lastSignInValuesForTesting(of handle: VPNConfigurationHandle) -> SessionSignIn? {
        signInValues[handle]
    }

    /// Makes a connected session reconnect, as after a change of network.
    public func reconnect(_ handle: VPNConfigurationHandle) {
        guard var session = sessions[handle], session.phase == .running, session.step == .connected else { return }
        session.step = .reconnecting
        session.connectedSince = nil
        sessions[handle] = session
        append(handle, .detail, "Event RECONNECTING")
        append(handle, .event, "Reconnecting")
        setStatus(.reasserting, for: handle)
        schedule(handle)
    }

    // MARK: - Sessions

    private func beginSession(_ handle: VPNConfigurationHandle, signIn: SessionSignIn?) {
        guard let record = records.first(where: { $0.handle == handle }) else { return }
        // Only one configuration can be active; the system stops the other.
        for other in sessions.keys where other != handle { beginStop(other) }
        lastErrors[handle] = nil
        guard let profile = try? Profile(providerConfiguration: record.providerConfiguration) else {
            // The extension cannot read the configuration and fails the start.
            setStatus(.connecting, for: handle)
            setStatus(.disconnecting, for: handle)
            setStatus(.disconnected, for: handle)
            lastErrors[handle] = Self.error(TunnelFailure(.profileInvalid, detail: "provider configuration"))
            return
        }
        var session = Session(profile: profile, start: now())
        if let validity = profile.certificateValidity, let reason = validity.failureReason(at: now()) {
            // The extension fails the start before it reads anything else.
            sessions[handle] = session
            let detail = "certificate valid from \(validity.notBefore.ISO8601Format()) to \(validity.notAfter.ISO8601Format())"
            append(handle, .event, Self.logLine(for: reason))
            append(handle, .event, "Cannot start")
            append(handle, .detail, "Cannot start: \(detail)")
            setStatus(.connecting, for: handle)
            finish(handle, failure: TunnelFailure(reason, detail: detail))
            return
        }
        let (use, values) = signInValues(for: profile, given: signIn)
        signInUses[handle] = use
        signInValues[handle] = values
        if !use.missing.isEmpty {
            // The extension fails the start before the session connects anywhere.
            sessions[handle] = session
            let names = SignInField.allCases.filter(use.missing.contains).map(Self.missingName)
            let detail = "missing \(names.joined(separator: ", "))"
            append(handle, .event, "Sign-in values missing")
            append(handle, .event, "Cannot start")
            append(handle, .detail, "Cannot start: \(detail)")
            setStatus(.connecting, for: handle)
            finish(handle, failure: TunnelFailure(.credentialsRequired, detail: detail))
            return
        }
        if values.privateKeyPassword == Self.rejectedPrivateKeyPassword {
            session.signInOutcome = .privateKeyPasswordRejected
        } else if values.password == Self.rejectedPassword
                    || values.staticChallengeResponse == Self.rejectedChallengeResponse {
            session.signInOutcome = .credentialsRejected
        }
        sessions[handle] = session
        let host = profile.serverHost.contains(":") ? "[\(profile.serverHost)]" : profile.serverHost
        append(handle, .event, "Connecting to \(host):\(profile.serverPort) (\(profile.transportProtocol))")
        setStatus(.connecting, for: handle)
        schedule(handle)
    }

    private func beginStop(_ handle: VPNConfigurationHandle) {
        guard var session = sessions[handle], session.phase != .stopping else { return }
        session.phase = .stopping
        sessions[handle] = session
        append(handle, .event, "Disconnecting")
        setStatus(.disconnecting, for: handle)
        schedule(handle)
    }

    /// One step of the session of `handle`; nothing if `expected` names an older session.
    private func step(_ handle: VPNConfigurationHandle, expected: UUID?) {
        guard var session = sessions[handle], expected == nil || expected == session.id else { return }
        switch (session.phase, session.step) {
        case (.starting, .preparing):
            if session.signInOutcome == .privateKeyPasswordRejected {
                let detail = "PKey::parse_pem: error in private key: bad decrypt"
                append(handle, .event, "The private key password was not accepted")
                append(handle, .detail, "Session ended: \(detail)")
                finish(handle, failure: TunnelFailure(.privateKeyPasswordRejected, detail: detail))
                return
            }
            session.step = .resolving
            sessions[handle] = session
            append(handle, .detail, "Event RESOLVE")
            append(handle, .event, "Resolving server address")
        case (.starting, .resolving):
            if session.profile.serverHost.lowercased().hasSuffix(Self.failingHostSuffix) {
                append(handle, .detail, "Event TRANSPORT_ERROR: DNS resolve error on '\(session.profile.serverHost)'")
                append(handle, .event, "Server name could not be resolved")
                finish(handle, failure: TunnelFailure(.serverNotResolved, detail: "RESOLVE_ERROR"))
                return
            }
            session.step = .contacting
            sessions[handle] = session
            append(handle, .detail, "Event WAIT")
            append(handle, .event, "Contacting the server")
        case (.starting, .contacting):
            if session.profile.serverHost.lowercased().hasSuffix(Self.silentHostSuffix) {
                // The lines and the detail the engine writes when its first-connect timeout
                // (30 s) runs out.
                append(handle, .event, "No answer from the server")
                append(handle, .detail, "No connection after 30 s; stopping")
                finish(handle, failure: TunnelFailure(.serverTimeout, detail: "no connection after 30 s"))
                return
            }
            session.step = .authenticating
            sessions[handle] = session
            append(handle, .detail, "Event CONNECTING")
            append(handle, .event, "TLS 1.3, TLS_AES_256_GCM_SHA384")
            append(handle, .detail, "Event GET_CONFIG")
            append(handle, .event, "Getting the configuration")
        case (.starting, .authenticating) where session.signInOutcome == .credentialsRejected:
            append(handle, .detail, "Event AUTH_FAILED")
            append(handle, .event, "User name, password or challenge answer rejected by the server")
            append(handle, .detail, "Session ended: AUTH_FAILED")
            finish(handle, failure: TunnelFailure(.credentialsRejected, detail: "AUTH_FAILED"))
            return
        case (.starting, .authenticating), (.running, .reconnecting):
            let date = now()
            let first = session.phase == .starting
            session.phase = .running
            session.step = .connected
            session.connectedSince = date
            session.countersStart = session.countersStart ?? date
            sessions[handle] = session
            if first {
                append(handle, .detail, "Event ASSIGN_IP")
                append(handle, .event, "Tunnel address \(Self.tunnelAddressIPv4), \(Self.tunnelAddressIPv6)")
            }
            append(handle, .detail, "Event CONNECTED")
            append(handle, .event, "Connected")
            if first {
                for number in stride(from: 1, through: extraLogLines, by: 1) {
                    append(handle, .event, "Test line \(number) of \(extraLogLines)")
                }
            }
            setStatus(.connected, for: handle)
        case (.running, .connected):
            // Only the automatic reconnect schedules this step.
            guard automaticReconnect != nil, !session.hasReconnectedByItself else { return }
            session.hasReconnectedByItself = true
            sessions[handle] = session
            reconnect(handle)
            return
        case (.stopping, _):
            finish(handle, failure: nil)
            return
        default:
            return
        }
        schedule(handle)
    }

    /// Ends the session: writes the snapshot, records a failure and reports the status.
    private func finish(_ handle: VPNConfigurationHandle, failure: TunnelFailure?) {
        guard sessions[handle] != nil else { return }
        timers[handle]?.cancel()
        timers[handle] = nil
        append(handle, .detail, "Event DISCONNECTED")
        append(handle, .event, "Disconnected")
        if let snapshotURL, let ended = sessions[handle] {
            try? LogSnapshot(profileName: ended.profile.name, sessionStart: ended.start,
                             entries: ended.log.entries).write(to: snapshotURL)
        }
        sessions[handle] = nil
        if let failure { lastErrors[handle] = Self.error(failure) }
        if status(of: handle) != .disconnecting { setStatus(.disconnecting, for: handle) }
        setStatus(.disconnected, for: handle)
    }

    /// Arms the timer for the next step of the session, if the timing is automatic and the
    /// session has a next step.
    private func schedule(_ handle: VPNConfigurationHandle) {
        guard case let .automatic(stepDelay, stopDelay) = timing, let session = sessions[handle] else { return }
        let delay: Duration
        switch (session.phase, session.step) {
        case (.stopping, _): delay = stopDelay
        case (.starting, _): delay = stepDelay
        case (.running, .reconnecting): delay = automaticReconnect?.duration ?? stepDelay
        case (.running, .connected) where automaticReconnect != nil && !session.hasReconnectedByItself:
            delay = automaticReconnect?.after ?? stepDelay
        default:
            timers[handle]?.cancel()
            return
        }
        let id = session.id
        let slot = timers[handle] ?? TaskSlot()
        timers[handle] = slot
        slot.replace(with: Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            self?.step(handle, expected: id)
        })
    }

    private func tunnelStatus(of session: Session) -> TunnelStatus {
        let established = session.countersStart != nil
        var received: Int64 = 0
        var sent: Int64 = 0
        if let start = session.countersStart {
            let seconds = max(0, now().timeIntervalSince(start))
            received = 6_000 + Int64(seconds * 185_000)
            sent = 4_000 + Int64(seconds * 23_000)
        }
        return TunnelStatus(phase: session.phase,
                            step: session.step,
                            connectedSince: session.step == .connected ? session.connectedSince : nil,
                            serverHost: session.profile.serverHost,
                            tunnelAddressIPv4: established ? Self.tunnelAddressIPv4 : nil,
                            tunnelAddressIPv6: established ? Self.tunnelAddressIPv6 : nil,
                            bytesReceived: received,
                            bytesSent: sent)
    }

    // MARK: - Sign-in

    /// The values a start of `profile` uses, by the engine's rules, and where each came
    /// from.
    private func signInValues(for profile: Profile, given: SessionSignIn?) -> (SignInUse, SessionSignIn) {
        let needs = profile.signIn
        var use = SignInUse()
        var values = SessionSignIn()
        guard needs.userNameAndPassword || needs.privateKeyPassword else { return (use, values) }
        var storedRead = false
        var storedValue: StoredCredentials?
        // Read only when the start lacks a value the store may have.
        func stored() -> StoredCredentials? {
            if !storedRead {
                storedRead = true
                storedValue = (try? secretStore?.data(for: profile.credentialsKey))
                    .flatMap { $0 }.flatMap(StoredCredentials.decode)
            }
            return storedValue
        }
        func value(_ field: SignInField, _ given: String?, _ fromStore: (StoredCredentials) -> String?) -> String? {
            if let given, !given.isEmpty {
                use.fromStart.insert(field)
                return given
            }
            if let kept = stored().flatMap(fromStore), !kept.isEmpty {
                use.fromStore.insert(field)
                return kept
            }
            use.missing.insert(field)
            return nil
        }
        if needs.userNameAndPassword {
            if let locked = needs.lockedUserName, !locked.isEmpty {
                // A fixed user name is used as it is; it comes from neither place.
                values.userName = locked
            } else {
                values.userName = value(.userName, given?.userName, \.userName)
            }
            values.password = value(.password, given?.password, \.password)
            if needs.staticChallenge != nil {
                // The answer is never stored; it comes with the start or not at all.
                if let response = given?.staticChallengeResponse, !response.isEmpty {
                    use.fromStart.insert(.staticChallengeResponse)
                    values.staticChallengeResponse = response
                } else {
                    use.missing.insert(.staticChallengeResponse)
                }
            }
        }
        if needs.privateKeyPassword {
            values.privateKeyPassword = value(.privateKeyPassword, given?.privateKeyPassword, \.privateKeyPassword)
        }
        return (use, values)
    }

    /// The engine's name of a missing value in the log, such as "password".
    private static func missingName(_ field: SignInField) -> String {
        switch field {
        case .userName: "user name"
        case .password: "password"
        case .staticChallengeResponse: "challenge answer"
        case .privateKeyPassword: "private key password"
        }
    }

    // MARK: - Helpers

    private func append(_ handle: VPNConfigurationHandle, _ kind: LogEntry.Kind, _ text: String) {
        sessions[handle]?.log.append(kind, text, date: now())
    }

    private func setStatus(_ status: VPNConnectionStatus, for handle: VPNConfigurationHandle) {
        statuses[handle] = status
        broadcaster.send(.statusChanged(handle, status))
    }

    private func persist() {
        defaults.set(records.map { record -> [String: Any] in
            ["handle": record.handle.rawValue,
             "configuration": record.providerConfiguration,
             "onDemand": record.isOnDemandEnabled]
        }, forKey: Self.storageKey)
    }

    /// The failure as the system hands it back: an NSError of the tunnel failure domain.
    private static func error(_ failure: TunnelFailure) -> NSError {
        NSError(domain: TunnelFailure.errorDomain, code: failure.errorCode, userInfo: failure.errorUserInfo)
    }

    private static let notFound = NSError(domain: NEVPNErrorDomain, code: NEVPNError.configurationInvalid.rawValue)
    /// As SystemVPNBackend reports a configuration that came back without the profile.
    private static let notSaved = NSError(domain: NEVPNErrorDomain,
                                          code: NEVPNError.configurationReadWriteFailed.rawValue)

    private static func logLine(for reason: TunnelFailure.Reason) -> String {
        switch reason {
        case .serverNotResolved: "Server name could not be resolved"
        case .serverTimeout: "No answer from the server"
        case .networkUnavailable: "No network"
        case .authenticationRejected: "Sign-in rejected by the server"
        case .serverCertificateRejected: "Server certificate not accepted"
        case .clientCertificateRejected: "Client certificate rejected by the server"
        case .tlsFailure: "TLS handshake failed"
        case .serverEndedSession: "The server ended the session"
        case .credentialsRequired: "The server asks for credentials"
        case .credentialsRejected: "User name, password or challenge answer rejected by the server"
        case .privateKeyPasswordRejected: "The private key password was not accepted"
        case .unsupportedSignIn: "The server asks for a sign-in step that is not supported"
        case .clientCertificateExpired: "The client certificate has expired"
        case .clientCertificateNotYetValid: "The client certificate is not valid yet"
        case .unsupportedServerConfiguration: "The tunnel could not be set up"
        default: "Connection error"
        }
    }
}
#endif
