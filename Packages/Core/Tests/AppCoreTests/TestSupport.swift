import Foundation
import XCTest

@testable import AppCore
@testable import Shared

/// Waits until `condition` holds, checking every few milliseconds, and fails after
/// `timeout`. Waits for a state, never for a fixed time.
@MainActor
func waitUntil(_ description: String, timeout: Duration = .seconds(5),
               file: StaticString = #filePath, line: UInt = #line,
               _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline {
            XCTFail("Timed out waiting until \(description)", file: file, line: line)
            return
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// A clock that tests move by hand.
@MainActor
final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

/// The models on a stand-in backend with an in-memory secret store, a UserDefaults suite of
/// their own and a snapshot file in the temporary folder.
@MainActor
final class Fixture {
    let suiteName = "AppCoreTests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let secrets: InMemorySecretStore
    let snapshotURL: URL
    let clock = TestClock()
    let backend: StandInVPNBackend
    var models: AppModels!

    var store: ProfileStore { models.store }
    var connection: ConnectionModel { models.connection }
    var settings: SettingsModel { models.settings }
    var log: LogModel { models.log }

    init(timing: StandInVPNBackend.Timing = .manual, secrets: [String: Data] = [:],
         prepare: (UserDefaults) -> Void = { _ in }) {
        defaults = UserDefaults(suiteName: suiteName)!
        prepare(defaults)
        self.secrets = InMemorySecretStore(secrets)
        snapshotURL = FileManager.default.temporaryDirectory.appendingPathComponent("appcore-snapshot-\(UUID().uuidString)")
        let clock = clock
        backend = StandInVPNBackend(defaults: defaults, snapshotURL: snapshotURL, secretStore: self.secrets,
                                    timing: timing, now: { clock.now })
        models = AppModels(backend: backend, secretStore: self.secrets, defaults: defaults, snapshotURL: snapshotURL,
                           pollInterval: .milliseconds(5), now: { clock.now })
    }

    func tearDown() {
        models = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: snapshotURL)
    }

    /// Adds a profile with what it needs to sign in and the credentials to store for it;
    /// each one is added a minute after the one before.
    @discardableResult
    func add(_ name: String, host: String = "vpn.example.net", signIn: SignInRequirements = .certificate,
             credentials: StoredCredentials? = nil) async throws -> Profile {
        clock.advance(by: 60)
        return try await store.add(ProfileCandidate(name: name, serverHost: host, serverPort: 1194,
                                                    transportProtocol: "UDP", signIn: signIn,
                                                    text: "client\nremote \(host) 1194\n", credentials: credentials))
    }

    /// The credentials in the secret store for `profile`, read directly.
    func storedCredentials(_ profile: Profile) throws -> StoredCredentials? {
        try secrets.data(for: profile.credentialsKey).flatMap(StoredCredentials.decode)
    }

    func handle(_ profile: Profile) -> VPNConfigurationHandle {
        store.handle(for: profile.id)!
    }

    /// Moves a manual stand-in one step and waits until the connection model shows `state`.
    func step(to state: ConnectionState, file: StaticString = #filePath, line: UInt = #line) async {
        backend.advance()
        await waitUntil("the state is \(state)", file: file, line: line) { connection.state == state }
    }

    /// Connects `profile` with a manual stand-in and walks it to connected.
    func connectFully(_ profile: Profile, file: StaticString = #filePath, line: UInt = #line) async {
        await connection.connect(profile.id)
        await waitUntil("connecting", file: file, line: line) { store.status(of: profile.id) == .connecting }
        for _ in 0..<4 { backend.advance() }
        await waitUntil("connected", file: file, line: line) { connection.state == .connected }
    }
}
