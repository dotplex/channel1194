// VPNBackend on NetworkExtension: one NETunnelProviderManager per profile. Kept thin: it
// translates calls and notifications and decides nothing. It needs the real device to run;
// on a Mac or in the simulator it only compiles.

import Foundation
import NetworkExtension
import Shared

@MainActor
public final class SystemVPNBackend: VPNBackend {
    /// Seconds a provider message may go unanswered before it counts as unanswered.
    static let messageTimeout: TimeInterval = 5

    private let providerBundleIdentifier: String
    private var managers: [VPNConfigurationHandle: NETunnelProviderManager] = [:]
    private let broadcaster = EventBroadcaster()
    private let observers = NotificationTokens()

    /// `providerBundleIdentifier` is the bundle identifier of the packet tunnel extension.
    public init(providerBundleIdentifier: String) {
        self.providerBundleIdentifier = providerBundleIdentifier
        let center = NotificationCenter.default
        observers.add(center.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] note in
            guard let connection = note.object as? NEVPNConnection else { return }
            let identifier = ObjectIdentifier(connection)
            let status = Self.status(connection.status)
            MainActor.assumeIsolated { self?.connectionChanged(identifier, status: status) }
        })
        observers.add(center.addObserver(forName: .NEVPNConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.broadcaster.send(.configurationsChanged) }
        })
    }

    // MARK: - VPNBackend

    public func loadConfigurations() async throws -> [VPNConfiguration] {
        let all = try await Self.loadAllManagers()
        var loaded: [VPNConfigurationHandle: NETunnelProviderManager] = [:]
        var result: [VPNConfiguration] = []
        for manager in all {
            // Skip a configuration of another provider. One without a provider identifier is
            // kept: tvOS drops the provider configuration, the provider identifier and the name
            // together when it cannot store the provider configuration. The system returns only
            // this app's configurations, so such a configuration is the app's; it is returned
            // without a profile id, as one whose owner is unknown.
            guard let configuration = manager.protocolConfiguration as? NETunnelProviderProtocol else { continue }
            if let identifier = configuration.providerBundleIdentifier, identifier != providerBundleIdentifier { continue }
            let providerConfiguration = configuration.providerConfiguration ?? [:]
            // The profile id is the handle; a configuration without one gets a handle that
            // lasts while this object lives.
            let handle = Profile.identifier(inProviderConfiguration: providerConfiguration)
                .map { VPNConfigurationHandle($0.uuidString) }
                ?? VPNConfigurationHandle("object-\(ObjectIdentifier(manager).hashValue)")
            guard loaded[handle] == nil else { continue }
            loaded[handle] = manager
            result.append(VPNConfiguration(handle: handle,
                                           providerConfiguration: providerConfiguration,
                                           status: Self.status(manager.connection.status),
                                           isOnDemandEnabled: manager.isOnDemandEnabled))
        }
        managers = loaded
        return result
    }

    public func save(_ profile: Profile, handle: VPNConfigurationHandle?) async throws -> VPNConfigurationHandle {
        let existing = handle.flatMap { managers[$0] }
        let manager = existing ?? NETunnelProviderManager()
        let configuration = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = providerBundleIdentifier
        configuration.serverAddress = profile.serverHost
        configuration.providerConfiguration = profile.providerConfiguration
        manager.protocolConfiguration = configuration
        manager.localizedDescription = profile.name
        try await Self.save(manager)
        try await Self.load(manager)
        // tvOS saves a provider configuration it cannot store without an error and loads it
        // back as nil. Without the profile id the save has not worked: a configuration this
        // call created is removed again, an existing one is left as it came back.
        let loaded = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:]
        guard Profile.identifier(inProviderConfiguration: loaded) == profile.id else {
            if existing == nil { try? await Self.remove(manager) }
            throw Self.notSaved
        }
        let newHandle = VPNConfigurationHandle(profile.id.uuidString)
        if let handle, handle != newHandle { managers[handle] = nil }
        managers[newHandle] = manager
        return newHandle
    }

    public func remove(_ handle: VPNConfigurationHandle) async throws {
        guard let manager = managers[handle] else { throw Self.notFound }
        try await Self.remove(manager)
        managers[handle] = nil
    }

    public func setOnDemand(_ enabled: Bool, for handle: VPNConfigurationHandle) async throws {
        guard let manager = managers[handle] else { throw Self.notFound }
        if enabled {
            let rule = NEOnDemandRuleConnect()
            rule.interfaceTypeMatch = .any
            manager.onDemandRules = [rule]
            // On-demand acts only on the enabled configuration.
            manager.isEnabled = true
        } else {
            manager.onDemandRules = []
        }
        manager.isOnDemandEnabled = enabled
        try await Self.save(manager)
        try await Self.load(manager)
    }

    public func start(_ handle: VPNConfigurationHandle, signIn: SessionSignIn?) async throws {
        guard let manager = managers[handle] else { throw Self.notFound }
        // NetworkExtension starts only an enabled configuration, saved and loaded again.
        if !manager.isEnabled {
            manager.isEnabled = true
            try await Self.save(manager)
            try await Self.load(manager)
        }
        // The values travel as start options; the extension reads them with
        // SessionSignIn(startOptions:).
        try manager.connection.startVPNTunnel(options: signIn?.startOptions)
    }

    public func stop(_ handle: VPNConfigurationHandle) {
        managers[handle]?.connection.stopVPNTunnel()
    }

    public func events() -> AsyncStream<VPNBackendEvent> {
        broadcaster.stream()
    }

    public func sendMessage(_ data: Data, to handle: VPNConfigurationHandle) async -> Data? {
        guard let session = managers[handle]?.connection as? NETunnelProviderSession else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let once = ResumeOnce(continuation)
            do {
                try session.sendProviderMessage(data) { response in once.resume(response) }
            } catch {
                once.resume(nil)
                return
            }
            // The handler is not called when the extension goes away mid-message.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.messageTimeout) { once.resume(nil) }
        }
    }

    public func lastDisconnectError(for handle: VPNConfigurationHandle) async -> (any Error)? {
        guard let connection = managers[handle]?.connection else { return nil }
        let error: NSError? = await withCheckedContinuation { continuation in
            connection.fetchLastDisconnectError { error in
                continuation.resume(returning: error as NSError?)
            }
        }
        return error
    }

    // MARK: - Helpers

    private func connectionChanged(_ identifier: ObjectIdentifier, status: VPNConnectionStatus) {
        guard let handle = managers.first(where: { ObjectIdentifier($0.value.connection) == identifier })?.key else { return }
        broadcaster.send(.statusChanged(handle, status))
    }

    private static let notFound = NSError(domain: NEVPNErrorDomain, code: NEVPNError.configurationInvalid.rawValue)
    /// The save reported no error, but the configuration came back without the profile.
    private static let notSaved = NSError(domain: NEVPNErrorDomain,
                                          code: NEVPNError.configurationReadWriteFailed.rawValue)

    nonisolated static func status(_ status: NEVPNStatus) -> VPNConnectionStatus {
        switch status {
        case .invalid: .invalid
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .connected: .connected
        case .reasserting: .reasserting
        case .disconnecting: .disconnecting
        @unknown default: .invalid
        }
    }

    // The completion-handler forms, so that no manager crosses an isolation boundary.

    private static func loadAllManagers() async throws -> [NETunnelProviderManager] {
        // The managers are new objects that nothing else holds; handing them over is safe.
        let loaded = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Handover, any Error>) in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: Handover(managers ?? [])) }
            }
        }
        return loaded.managers
    }

    private static func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            manager.saveToPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private static func load(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            manager.loadFromPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private static func remove(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            manager.removeFromPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}

/// Managers handed from the completion handler to the main actor.
private struct Handover: @unchecked Sendable {
    let managers: [NETunnelProviderManager]
    init(_ managers: [NETunnelProviderManager]) { self.managers = managers }
}

/// Notification observers, removed when released.
private final class NotificationTokens {
    private var tokens: [any NSObjectProtocol] = []

    func add(_ token: any NSObjectProtocol) {
        tokens.append(token)
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }
}

/// Resumes a continuation once; later calls do nothing.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?

    init(_ continuation: CheckedContinuation<Data?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Data?) {
        let pending: CheckedContinuation<Data?, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}
