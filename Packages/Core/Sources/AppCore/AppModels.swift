// The models of the app, wired to one backend: the system's VPN configurations on a
// device, the stand-in in the simulator. Tests and previews build the same graph on a
// stand-in of their own.

import Foundation
import Shared

@MainActor
public final class AppModels {
    public let backend: any VPNBackend
    public let store: ProfileStore
    public let settings: SettingsModel
    public let connection: ConnectionModel
    public let log: LogModel

    /// Builds the models on `backend`.
    /// - Parameters:
    ///   - secretStore: holds the profile texts and the stored credentials.
    ///   - defaults: holds the profile used last and the settings.
    ///   - snapshotURL: where the extension writes the last session's log.
    ///   - pollInterval: how often the visible screens ask the extension for news.
    public init(backend: any VPNBackend, secretStore: any SecretStore, defaults: UserDefaults,
                snapshotURL: URL?, pollInterval: Duration = .seconds(1), now: @escaping () -> Date = Date.init) {
        self.backend = backend
        store = ProfileStore(backend: backend, secretStore: secretStore, defaults: defaults, now: now)
        settings = SettingsModel(store: store, defaults: defaults)
        connection = ConnectionModel(store: store, settings: settings, pollInterval: pollInterval)
        log = LogModel(store: store, snapshotURL: snapshotURL, pollInterval: pollInterval)
    }

    /// The models for the app: on the system's VPN configurations, or on the stand-in when
    /// built for the simulator, which keeps its configurations in `defaults` and reads the
    /// stored credentials from `secretStore` as the extension does.
    /// - Parameter extensionBundleIdentifier: the bundle identifier of the packet tunnel
    ///   extension.
    public static func make(extensionBundleIdentifier: String, secretStore: any SecretStore,
                            defaults: UserDefaults, snapshotURL: URL) -> AppModels {
        #if targetEnvironment(simulator)
        let backend: any VPNBackend = StandInVPNBackend(defaults: defaults, snapshotURL: snapshotURL,
                                                        secretStore: secretStore)
        #else
        let backend: any VPNBackend = SystemVPNBackend(providerBundleIdentifier: extensionBundleIdentifier)
        #endif
        return AppModels(backend: backend, secretStore: secretStore, defaults: defaults, snapshotURL: snapshotURL)
    }

    /// Loads the profiles. Call at launch, and again when the user asks after a failure,
    /// which `store.loadFailed` reports; the error is the backend's.
    public func load() async throws {
        try await store.reload()
    }
}
