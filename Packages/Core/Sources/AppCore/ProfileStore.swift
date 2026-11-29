// The imported profiles: their metadata in one VPN configuration each, their text and the
// credentials kept for them in the secret store, and the profile used last in UserDefaults.
// The store also follows the connection status of every configuration, so that the other
// models can tell which profile is active.

import Foundation
import Observation
import Shared

/// Why a change to the profiles was refused.
public enum ProfileStoreError: Error, Equatable, Sendable {
    /// The name is blank once cleaned up.
    case invalidName
    /// No profile with this id.
    case profileNotFound
}

/// A change of a configuration's connection status, as the store saw it.
struct StatusTransition: Sendable {
    var profileID: UUID
    var handle: VPNConfigurationHandle
    var old: VPNConnectionStatus
    var new: VPNConnectionStatus
    /// The session was stopped on request of the app (a disconnect, a switch of profile, a
    /// deletion), not by itself.
    var wasStopRequested: Bool
}

@MainActor
@Observable
public final class ProfileStore {
    /// The UserDefaults key of the id of the profile used last.
    public static let lastUsedKey = "lastUsedProfileID"
    /// Seconds a stop may take before the store goes on anyway.
    static let stopTimeout: Duration = .seconds(15)

    /// The profiles, by date added, then by name.
    public private(set) var profiles: [Profile] = []
    /// The profiles have been loaded once.
    public private(set) var isLoaded = false
    /// The configurations could not be read, and no load has succeeded yet: the empty list
    /// does not mean that there are no profiles.
    public private(set) var loadFailed = false
    private var statuses: [UUID: VPNConnectionStatus] = [:]
    private var storedLastUsedID: UUID?
    /// What the screens show of each profile's stored credentials, kept here because the
    /// secret store cannot be observed. Loaded with the profiles, updated on every change.
    private var credentialSummaries: [UUID: CredentialSummary] = [:]

    @ObservationIgnored let backend: any VPNBackend
    @ObservationIgnored private let secretStore: any SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    /// The clock, also for the connection model's check of a certificate's validity.
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private var handles: [UUID: VPNConfigurationHandle] = [:]
    @ObservationIgnored private var onDemand: [UUID: Bool] = [:]
    @ObservationIgnored private var stopRequests: Set<UUID> = []
    @ObservationIgnored private var waiters: [UUID: [Waiter]] = [:]
    @ObservationIgnored private var transitionObservers: [(StatusTransition) -> Void] = []
    @ObservationIgnored private var lastUsedObservers: [() -> Void] = []
    @ObservationIgnored private var credentialsObservers: [(UUID) -> Void] = []
    @ObservationIgnored private let subscription = TaskSlot()
    @ObservationIgnored private let reloadSlot = TaskSlot()

    public init(backend: any VPNBackend, secretStore: any SecretStore, defaults: UserDefaults,
                now: @escaping () -> Date = Date.init) {
        self.backend = backend
        self.secretStore = secretStore
        self.defaults = defaults
        self.now = now
        storedLastUsedID = defaults.string(forKey: Self.lastUsedKey).flatMap(UUID.init(uuidString:))
        let events = backend.events()
        subscription.replace(with: Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        })
    }

    // MARK: - Reading

    /// The id of the profile used last; the first profile when none was used or the one used
    /// last is gone; nil without profiles.
    public var lastUsedID: UUID? {
        if let storedLastUsedID, profiles.contains(where: { $0.id == storedLastUsedID }) { return storedLastUsedID }
        return profiles.first?.id
    }

    public var lastUsedProfile: Profile? {
        lastUsedID.flatMap(profile)
    }

    public func profile(_ id: UUID) -> Profile? {
        profiles.first { $0.id == id }
    }

    /// The connection status of a profile's configuration.
    public func status(of id: UUID) -> VPNConnectionStatus {
        statuses[id] ?? .disconnected
    }

    /// The profile whose configuration is not disconnected, if any.
    public var activeProfileID: UUID? {
        profiles.first { status(of: $0.id).isActive }?.id
    }

    // MARK: - Credentials

    /// The credentials stored for a profile; nil if there are none or they cannot be read.
    /// Reads the secret store; for what a screen shows, use `userName(for:)` and
    /// `hasSavedPassword(_:)`, which are observed.
    public func credentials(for id: UUID) -> StoredCredentials? {
        Self.readCredentials(id, from: secretStore)
    }

    /// The user name stored for a profile, if any. Observed.
    public func userName(for id: UUID) -> String? {
        credentialSummaries[id]?.userName
    }

    /// A password of either kind is stored for a profile. Observed.
    public func hasSavedPassword(_ id: UUID) -> Bool {
        credentialSummaries[id]?.hasPassword ?? false
    }

    /// A sign-in password (the one sent with the user name) is stored for a profile.
    /// Observed.
    public func hasSavedSignInPassword(_ id: UUID) -> Bool {
        credentialSummaries[id]?.hasSignInPassword ?? false
    }

    /// A private-key password is stored for a profile. Observed.
    public func hasSavedPrivateKeyPassword(_ id: UUID) -> Bool {
        credentialSummaries[id]?.hasPrivateKeyPassword ?? false
    }

    /// Stores credentials for a profile by the rule for saving: passwords only if the
    /// profile allows saving them, the user name whenever one is given. Nil, or credentials
    /// that are empty once the rule is applied, remove the stored item.
    public func setCredentials(_ credentials: StoredCredentials?, for id: UUID) throws {
        guard let profile = profile(id) else { throw ProfileStoreError.profileNotFound }
        let storable = credentials.flatMap { Self.storable($0, for: profile.signIn) }
        if let storable {
            try secretStore.setData(try storable.encoded(), for: profile.credentialsKey)
        } else {
            try secretStore.removeData(for: profile.credentialsKey)
        }
        credentialSummaries[id] = storable.map(CredentialSummary.init)
        credentialsObservers.forEach { $0(id) }
    }

    /// `credentials` as they may be stored for a profile with `requirements`: a password
    /// only if the profile asks for it and allows saving it; the user name whenever one is
    /// given. Nil if nothing is left.
    static func storable(_ credentials: StoredCredentials, for requirements: SignInRequirements)
        -> StoredCredentials? {
        let save = requirements.allowsPasswordSave
        let kept = StoredCredentials(
            userName: credentials.userName.flatMap { $0.isEmpty ? nil : $0 },
            password: save && requirements.userNameAndPassword ? credentials.password : nil,
            privateKeyPassword: save && requirements.privateKeyPassword ? credentials.privateKeyPassword : nil)
        return kept.isEmpty ? nil : kept
    }

    private static func readCredentials(_ id: UUID, from store: any SecretStore) -> StoredCredentials? {
        let key = id.uuidString + Profile.credentialsKeySuffix
        return (try? store.data(for: key)).flatMap { $0 }.flatMap(StoredCredentials.decode)
    }

    // MARK: - Loading

    /// Loads the configurations. Configurations that cannot be decoded are left alone and
    /// not shown. Profile texts without a configuration are removed.
    public func reload() async throws {
        let configurations: [VPNConfiguration]
        do {
            configurations = try await backend.loadConfigurations()
        } catch {
            // A later failure keeps the profiles of the last load.
            if !isLoaded { loadFailed = true }
            throw error
        }
        let previousLastUsed = lastUsedID
        var list: [Profile] = []
        var newHandles: [UUID: VPNConfigurationHandle] = [:]
        var newStatuses: [UUID: VPNConnectionStatus] = [:]
        var newOnDemand: [UUID: Bool] = [:]
        var keptIDs = Set<UUID>()
        var unknownOwner = false
        for configuration in configurations {
            if let profile = configuration.profile {
                guard newHandles[profile.id] == nil else { continue }
                list.append(profile)
                newHandles[profile.id] = configuration.handle
                newStatuses[profile.id] = configuration.status
                newOnDemand[profile.id] = configuration.isOnDemandEnabled
                keptIDs.insert(profile.id)
            } else if let id = configuration.profileID {
                keptIDs.insert(id)
            } else {
                unknownOwner = true
            }
        }
        let oldStatuses = statuses
        handles = newHandles
        onDemand = newOnDemand
        statuses = newStatuses
        profiles = Self.sorted(list)
        credentialSummaries = Self.summaries(of: list, from: secretStore)
        storedLastUsedID = defaults.string(forKey: Self.lastUsedKey).flatMap(UUID.init(uuidString:))
        isLoaded = true
        loadFailed = false
        // A configuration whose owner cannot be told might own any item; keep them all then.
        if !unknownOwner { removeItems(except: keptIDs) }
        for (id, status) in statuses where !status.isActive { resolveWaiters(id) }
        if lastUsedID != previousLastUsed { notifyLastUsed() }
        // Changes that happened while no notification arrived, such as at launch.
        for (id, status) in statuses {
            let old = oldStatuses[id] ?? .disconnected
            if old != status, let handle = handles[id] { notifyTransition(id, handle: handle, old: old, new: status) }
        }
    }

    /// Removes the texts and credentials of profiles that are not in `kept`.
    private func removeItems(except kept: Set<UUID>) {
        guard let keys = try? secretStore.allKeys() else { return }
        // Only keys shaped like a profile id, or a profile id with the credentials suffix,
        // belong to the store.
        for key in keys {
            guard let id = UUID(uuidString: key) ?? Profile.identifier(inCredentialsKey: key),
                  !kept.contains(id) else { continue }
            try? secretStore.removeData(for: key)
        }
    }

    private static func summaries(of profiles: [Profile], from store: any SecretStore) -> [UUID: CredentialSummary] {
        var summaries: [UUID: CredentialSummary] = [:]
        for profile in profiles {
            summaries[profile.id] = readCredentials(profile.id, from: store).map(CredentialSummary.init)
        }
        return summaries
    }

    // MARK: - Changing

    /// Stores a checked profile: its text and its credentials (by the rule for saving of
    /// `setCredentials`) first, then its configuration. If the configuration cannot be
    /// saved, the text and the credentials are removed again.
    @discardableResult
    public func add(_ candidate: ProfileCandidate) async throws -> Profile {
        let name = ProfileCheck.sanitizedName(candidate.name)
        guard !name.isEmpty else { throw ProfileStoreError.invalidName }
        let profile = Profile(name: name, serverHost: candidate.serverHost, serverPort: candidate.serverPort,
                              transportProtocol: candidate.transportProtocol, added: now(), signIn: candidate.signIn,
                              certificateValidity: candidate.certificateValidity)
        let previousLastUsed = lastUsedID
        let credentials = candidate.credentials.flatMap { Self.storable($0, for: profile.signIn) }
        try secretStore.setData(Data(candidate.text.utf8), for: profile.secretKey)
        let handle: VPNConfigurationHandle
        do {
            if let credentials { try secretStore.setData(try credentials.encoded(), for: profile.credentialsKey) }
            handle = try await backend.save(profile, handle: nil)
        } catch {
            try? secretStore.removeData(for: profile.credentialsKey)
            try? secretStore.removeData(for: profile.secretKey)
            throw error
        }
        credentialSummaries[profile.id] = credentials.map(CredentialSummary.init)
        handles[profile.id] = handle
        onDemand[profile.id] = false
        statuses[profile.id] = .disconnected
        profiles = Self.sorted(profiles + [profile])
        if lastUsedID != previousLastUsed { notifyLastUsed() }
        return profile
    }

    public func rename(_ id: UUID, to newName: String) async throws {
        let name = ProfileCheck.sanitizedName(newName)
        guard !name.isEmpty else { throw ProfileStoreError.invalidName }
        guard var profile = profile(id), let handle = handles[id] else { throw ProfileStoreError.profileNotFound }
        guard profile.name != name else { return }
        profile.name = name
        handles[id] = try await backend.save(profile, handle: handle)
        profiles = Self.sorted(profiles.map { $0.id == id ? profile : $0 })
    }

    /// Removes a profile: stops its session first if it has one, then removes the
    /// configuration, the text and the credentials.
    public func delete(_ id: UUID) async throws {
        guard profile(id) != nil else { throw ProfileStoreError.profileNotFound }
        let previousLastUsed = lastUsedID
        if let handle = handles[id] {
            if status(of: id).isActive { await stop(id) }
            try await backend.remove(handle)
        }
        try? secretStore.removeData(for: id.uuidString)
        try? secretStore.removeData(for: id.uuidString + Profile.credentialsKeySuffix)
        credentialSummaries[id] = nil
        handles[id] = nil
        onDemand[id] = nil
        statuses[id] = nil
        stopRequests.remove(id)
        profiles.removeAll { $0.id == id }
        if storedLastUsedID == id {
            storedLastUsedID = nil
            defaults.removeObject(forKey: Self.lastUsedKey)
        }
        resolveWaiters(id)
        if lastUsedID != previousLastUsed { notifyLastUsed() }
    }

    /// Makes `id` the profile used last.
    public func markUsed(_ id: UUID) {
        guard profile(id) != nil else { return }
        let previous = lastUsedID
        storedLastUsedID = id
        defaults.set(id.uuidString, forKey: Self.lastUsedKey)
        if previous != id { notifyLastUsed() }
    }

    // MARK: - Sessions (for the other models)

    func handle(for id: UUID) -> VPNConfigurationHandle? {
        handles[id]
    }

    func isOnDemandEnabled(_ id: UUID) -> Bool {
        onDemand[id] ?? false
    }

    func setOnDemand(_ enabled: Bool, for id: UUID) async throws {
        guard let handle = handles[id] else { throw ProfileStoreError.profileNotFound }
        try await backend.setOnDemand(enabled, for: handle)
        if handles[id] != nil { onDemand[id] = enabled }
    }

    /// Stops the session of `id` on request of the app and waits until it has ended or the
    /// stop timeout has passed. Connect On Demand is turned off first for this
    /// configuration, or the system would start it again at once.
    func stop(_ id: UUID) async {
        guard let handle = handles[id], status(of: id).isActive else { return }
        stopRequests.insert(id)
        if isOnDemandEnabled(id) { try? await setOnDemand(false, for: id) }
        guard status(of: id).isActive else { return }
        backend.stop(handle)
        await waitUntilInactive(id)
    }

    /// Returns when the configuration of `id` is no longer active, or after the timeout.
    func waitUntilInactive(_ id: UUID, timeout: Duration = ProfileStore.stopTimeout) async {
        guard status(of: id).isActive else { return }
        let waiter = Waiter()
        waiters[id, default: []].append(waiter)
        let timer = Task { [weak waiter] in
            try? await Task.sleep(for: timeout)
            waiter?.resume()
        }
        await waiter.wait()
        timer.cancel()
    }

    func addTransitionObserver(_ observer: @escaping (StatusTransition) -> Void) {
        transitionObservers.append(observer)
    }

    func addLastUsedObserver(_ observer: @escaping () -> Void) {
        lastUsedObservers.append(observer)
    }

    /// `observer` is called with the profile id after `setCredentials` changed what is
    /// stored for a profile.
    func addCredentialsObserver(_ observer: @escaping (UUID) -> Void) {
        credentialsObservers.append(observer)
    }

    // MARK: - Events

    private func handle(_ event: VPNBackendEvent) {
        switch event {
        case .statusChanged(let handle, let status):
            guard let id = handles.first(where: { $0.value == handle })?.key else { return }
            let old = self.status(of: id)
            guard old != status else { return }
            statuses[id] = status
            if old.isActive && !status.isActive { resolveWaiters(id) }
            notifyTransition(id, handle: handle, old: old, new: status)
        case .configurationsChanged:
            reloadSlot.replace(with: Task { [weak self] in
                try? await self?.reload()
            })
        }
    }

    private func notifyTransition(_ id: UUID, handle: VPNConfigurationHandle, old: VPNConnectionStatus,
                                  new: VPNConnectionStatus) {
        var requested = false
        if old.isActive && !new.isActive {
            requested = stopRequests.remove(id) != nil
        } else if !old.isActive && new.isActive {
            stopRequests.remove(id)
        }
        let transition = StatusTransition(profileID: id, handle: handle, old: old, new: new, wasStopRequested: requested)
        transitionObservers.forEach { $0(transition) }
    }

    private func resolveWaiters(_ id: UUID) {
        let pending = waiters.removeValue(forKey: id) ?? []
        pending.forEach { $0.resume() }
    }

    private func notifyLastUsed() {
        lastUsedObservers.forEach { $0() }
    }

    private static func sorted(_ profiles: [Profile]) -> [Profile] {
        profiles.sorted { a, b in
            if a.added != b.added { return a.added < b.added }
            let order = a.name.localizedStandardCompare(b.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
    }
}

/// What the screens show of a profile's stored credentials; never a password.
private struct CredentialSummary: Equatable {
    var userName: String?
    var hasPassword: Bool
    var hasSignInPassword: Bool
    var hasPrivateKeyPassword: Bool

    init(_ credentials: StoredCredentials) {
        userName = credentials.userName
        hasPassword = credentials.hasPassword
        hasSignInPassword = !(credentials.password?.isEmpty ?? true)
        hasPrivateKeyPassword = !(credentials.privateKeyPassword?.isEmpty ?? true)
    }
}

/// A one-shot signal that one task waits for. Main actor only.
@MainActor
final class Waiter {
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    func wait() async {
        if done { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func resume() {
        guard !done else { return }
        done = true
        continuation?.resume()
        continuation = nil
    }
}
