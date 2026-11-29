// What the app needs from the system's VPN configurations: one configuration per profile,
// its connection status, starting and stopping it, and messages to the running extension.
// SystemVPNBackend implements it on NetworkExtension; StandInVPNBackend replaces the system
// in the simulator, in previews and in tests.

import Foundation
import Shared

/// Identifies one VPN configuration for as long as it exists.
public struct VPNConfigurationHandle: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

/// The system's connection status of a configuration (NEVPNStatus).
public enum VPNConnectionStatus: Sendable, Equatable, CaseIterable {
    /// The configuration is not set up or not enabled.
    case invalid
    case disconnected
    case connecting
    case connected
    /// Re-establishing after a loss of the network or the server.
    case reasserting
    case disconnecting

    /// A session exists: anything but disconnected or invalid.
    public var isActive: Bool {
        switch self {
        case .invalid, .disconnected: false
        case .connecting, .connected, .reasserting, .disconnecting: true
        }
    }
}

/// One VPN configuration as loaded from the system.
public struct VPNConfiguration: Sendable, Equatable {
    public var handle: VPNConfigurationHandle
    /// The decoded profile; nil when the provider configuration cannot be decoded.
    public var profile: Profile?
    /// The profile id, read on its own; present also for most configurations whose profile
    /// cannot be decoded.
    public var profileID: UUID?
    public var status: VPNConnectionStatus
    public var isOnDemandEnabled: Bool

    public init(handle: VPNConfigurationHandle, profile: Profile?, profileID: UUID?,
                status: VPNConnectionStatus, isOnDemandEnabled: Bool) {
        self.handle = handle
        self.profile = profile
        self.profileID = profile?.id ?? profileID
        self.status = status
        self.isOnDemandEnabled = isOnDemandEnabled
    }

    /// Reads the profile from a provider configuration.
    public init(handle: VPNConfigurationHandle, providerConfiguration: [String: Any]?,
                status: VPNConnectionStatus, isOnDemandEnabled: Bool) {
        let dictionary = providerConfiguration ?? [:]
        self.init(handle: handle,
                  profile: try? Profile(providerConfiguration: dictionary),
                  profileID: Profile.identifier(inProviderConfiguration: dictionary),
                  status: status,
                  isOnDemandEnabled: isOnDemandEnabled)
    }
}

/// Something that happened to the configurations.
public enum VPNBackendEvent: Sendable, Equatable {
    case statusChanged(VPNConfigurationHandle, VPNConnectionStatus)
    /// Configurations were added, changed or removed outside the app's own calls, or the
    /// system says so without saying which; reload them.
    case configurationsChanged
}

/// The system's VPN configurations. All methods run on the main actor; none blocks.
@MainActor
public protocol VPNBackend: AnyObject {
    /// All configurations of the app.
    func loadConfigurations() async throws -> [VPNConfiguration]

    /// Saves `profile` into the configuration `handle`, or into a new configuration when
    /// `handle` is nil, and returns the configuration's handle.
    func save(_ profile: Profile, handle: VPNConfigurationHandle?) async throws -> VPNConfigurationHandle

    /// Removes a configuration; a running session of it ends.
    func remove(_ handle: VPNConfigurationHandle) async throws

    /// Turns Connect On Demand on or off for a configuration.
    func setOnDemand(_ enabled: Bool, for handle: VPNConfigurationHandle) async throws

    /// Starts a session with the sign-in values for this connect, nil when there are none
    /// (the extension then reads the stored ones). Returns once the system accepted the
    /// start; progress and the outcome arrive as status changes.
    func start(_ handle: VPNConfigurationHandle, signIn: SessionSignIn?) async throws

    /// Asks a session to stop. The end arrives as status changes.
    func stop(_ handle: VPNConfigurationHandle)

    /// Status changes of all configurations, from now on. Each call returns a stream of its
    /// own; it ends when the consuming task is cancelled.
    func events() -> AsyncStream<VPNBackendEvent>

    /// Sends a provider message to the running session of `handle`. Nil when no session
    /// answers.
    func sendMessage(_ data: Data, to handle: VPNConfigurationHandle) async -> Data?

    /// The error the last session of `handle` ended with, or nil.
    func lastDisconnectError(for handle: VPNConfigurationHandle) async -> (any Error)?
}

/// Broadcasts events to every open stream. Main actor only.
@MainActor
final class EventBroadcaster {
    private var continuations: [UUID: AsyncStream<VPNBackendEvent>.Continuation] = [:]

    func stream() -> AsyncStream<VPNBackendEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: VPNBackendEvent.self)
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    func send(_ event: VPNBackendEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }

    /// The number of open streams. For tests.
    var count: Int { continuations.count }

    deinit {
        for continuation in continuations.values { continuation.finish() }
    }
}

/// Holds a task and cancels it when replaced or released.
final class TaskSlot {
    private(set) var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    func replace(with task: Task<Void, Never>?) {
        self.task?.cancel()
        self.task = task
    }

    func cancel() {
        replace(with: nil)
    }

    deinit {
        task?.cancel()
    }
}
