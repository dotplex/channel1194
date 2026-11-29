import Foundation
import XCTest

@testable import AppCore
@testable import Shared

@MainActor
final class ConnectionModelTests: XCTestCase {
    private var fixture: Fixture!

    override func setUp() async throws {
        fixture = Fixture()
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var store: ProfileStore { fixture.store }
    private var connection: ConnectionModel { fixture.connection }
    private var backend: StandInVPNBackend { fixture.backend }

    private struct Failure: Error {}

    func testNoProfile() async throws {
        try await store.reload()
        XCTAssertEqual(connection.state, .notConnected)
        XCTAssertNil(connection.primaryAction)
        XCTAssertNil(connection.activeProfile)
        XCTAssertNil(connection.serverHost)
        XCTAssertNil(connection.details)
        await connection.connect()
        XCTAssertEqual(connection.state, .notConnected)
    }

    func testWholeSession() async throws {
        let home = try await fixture.add("Home")
        XCTAssertEqual(connection.activeProfile, home)
        XCTAssertEqual(connection.primaryAction, .connect)
        XCTAssertEqual(connection.serverHost, "vpn.example.net")
        connection.isVisible = true

        await connection.performPrimaryAction()
        XCTAssertEqual(connection.state, .connecting(.preparing))
        XCTAssertEqual(connection.primaryAction, .cancel)
        await waitUntil("the extension's status is known") { connection.tunnelStatus?.step == .preparing }

        await fixture.step(to: .connecting(.resolving))
        await fixture.step(to: .connecting(.contacting))
        await fixture.step(to: .connecting(.authenticating))
        XCTAssertNil(connection.details)
        XCTAssertEqual(connection.primaryAction, .cancel)

        await fixture.step(to: .connected)
        XCTAssertEqual(connection.primaryAction, .disconnect)
        await waitUntil("the details are known") { connection.details?.tunnelAddressIPv4 != nil }
        let connectedAt = fixture.clock.now
        fixture.clock.advance(by: 10)
        await waitUntil("the counters grow") { (connection.details?.bytesReceived ?? 0) > 1_000_000 }
        let details = try XCTUnwrap(connection.details)
        XCTAssertEqual(details.serverHost, "vpn.example.net")
        XCTAssertEqual(details.connectedSince, connectedAt)
        XCTAssertEqual(details.tunnelAddressIPv4, StandInVPNBackend.tunnelAddressIPv4)
        XCTAssertEqual(details.tunnelAddressIPv6, StandInVPNBackend.tunnelAddressIPv6)
        XCTAssertGreaterThan(details.bytesSent, 0)

        let disconnect = Task { await connection.performPrimaryAction() }
        await waitUntil("disconnecting") { connection.state == .disconnecting }
        XCTAssertNil(connection.primaryAction)
        XCTAssertNil(connection.details)
        await fixture.step(to: .notConnected)
        await disconnect.value
        XCTAssertNil(connection.failure)
        XCTAssertNil(connection.tunnelStatus)
        XCTAssertEqual(connection.primaryAction, .connect)
        XCTAssertEqual(connection.activeProfile, home)
    }

    func testStepsNeedTheScreen() async throws {
        let home = try await fixture.add("Home")
        await connection.connect(home.id)
        await waitUntil("connecting") { store.status(of: home.id) == .connecting }
        backend.advance()
        backend.advance()
        // Without the screen no status is asked for; the step stays at the start.
        XCTAssertEqual(connection.state, .connecting(.preparing))
        XCTAssertFalse(connection.isPolling)
        connection.isVisible = true
        await waitUntil("the step is seen") { connection.state == .connecting(.contacting) }
    }

    func testCancelWhileConnecting() async throws {
        let home = try await fixture.add("Home")
        connection.isVisible = true
        await connection.connect(home.id)
        await fixture.step(to: .connecting(.resolving))
        let cancel = Task { await connection.performPrimaryAction() }
        await waitUntil("disconnecting") { connection.state == .disconnecting }
        await fixture.step(to: .notConnected)
        await cancel.value
        XCTAssertNil(connection.failure)
    }

    func testCancelBeforeTheSystemReports() async throws {
        // Cancel at whatever point the start has reached: the outcome is the same.
        let home = try await fixture.add("Home")
        let connect = Task { await connection.connect(home.id) }
        await waitUntil("pending") { connection.pendingProfileID != nil || store.status(of: home.id).isActive }
        let cancel = Task { await connection.disconnect() }
        await connect.value
        await waitUntil("stopped") {
            if backend.status(of: fixture.handle(home)) == .disconnecting { backend.advance() }
            return connection.state == .notConnected && !backend.status(of: fixture.handle(home)).isActive
                && !store.status(of: home.id).isActive
        }
        await cancel.value
        XCTAssertNil(connection.pendingProfileID)
        XCTAssertNil(connection.failure)
    }

    func testFailingProfile() async throws {
        let broken = try await fixture.add("Broken", host: "nowhere.invalid")
        connection.isVisible = true
        await connection.connect(broken.id)
        await fixture.step(to: .connecting(.resolving))
        backend.advance()
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure?.reason, .serverNotResolved)
        XCTAssertEqual(connection.state, .notConnected)
        XCTAssertEqual(connection.primaryAction, .connect)

        // The failure stays until the next attempt.
        connection.isVisible = false
        connection.isVisible = true
        XCTAssertEqual(connection.failure?.reason, .serverNotResolved)
        await connection.connect()
        XCTAssertNil(connection.failure)
        XCTAssertEqual(connection.state, .connecting(.preparing))
    }

    /// A profile whose certificate is expired or not valid yet by the store's clock fails at
    /// once, without a start and without asking for its sign-in; once valid it connects.
    func testCertificateOutsideItsValidityIsNotStarted() async throws {
        let now = fixture.clock.now
        let validity = CertificateValidity(notBefore: now.addingTimeInterval(3600), notAfter: now.addingTimeInterval(7200))
        try await store.reload()
        let profile = try await store.add(ProfileCandidate(
            name: "Dated", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP",
            signIn: SignInRequirements(clientCertificate: true, userNameAndPassword: true), text: "client\n",
            certificateValidity: validity))
        XCTAssertEqual(profile.certificateValidity, validity)

        // Not valid yet: no Sign In screen, although nothing is stored.
        XCTAssertNil(connection.signInPrompt(forConnecting: profile.id))
        XCTAssertNotNil(connection.signInDetailsPrompt(for: profile.id))
        await connection.connect(profile.id)
        XCTAssertEqual(connection.failure, TunnelFailure(.clientCertificateNotYetValid))
        XCTAssertEqual(connection.state, .notConnected)
        XCTAssertNil(connection.pendingProfileID)
        XCTAssertNil(backend.lastSignInUse(of: fixture.handle(profile)), "the backend was never started")
        XCTAssertEqual(connection.activeProfile?.id, profile.id)

        // Expired.
        fixture.clock.advance(by: 7201)
        XCTAssertNil(connection.signInPrompt(forConnecting: profile.id))
        await connection.connect(profile.id)
        XCTAssertEqual(connection.failure, TunnelFailure(.clientCertificateExpired))
        XCTAssertNil(backend.lastSignInUse(of: fixture.handle(profile)))

        // Valid: the Sign In screen is asked for again, and the start goes ahead.
        fixture.clock.advance(by: -3600)
        XCTAssertNotNil(connection.signInPrompt(forConnecting: profile.id))
        await connection.connect(profile.id, entry: SignInEntry(userName: "jane", password: "secret"))
        XCTAssertNil(connection.failure)
        await waitUntil("connecting") { store.status(of: profile.id) == .connecting }
    }

    /// A start the app did not check, such as one by Connect On Demand, is ended by the
    /// stand-in as the extension ends it.
    func testStandInEndsAStartWithAnExpiredCertificate() async throws {
        let now = fixture.clock.now
        try await store.reload()
        let profile = try await store.add(ProfileCandidate(
            name: "Old", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP", text: "client\n",
            certificateValidity: CertificateValidity(notBefore: now.addingTimeInterval(-7200),
                                                     notAfter: now.addingTimeInterval(-3600))))
        try await backend.start(fixture.handle(profile), signIn: nil)
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure?.reason, .clientCertificateExpired)
        XCTAssertEqual(store.status(of: profile.id), .disconnected)
    }

    /// A server host ending in ".silent" never answers: the attempt times out after the
    /// contacting step.
    func testSilentServerTimesOut() async throws {
        let silent = try await fixture.add("Silent", host: "nobody.silent")
        connection.isVisible = true
        await connection.connect(silent.id)
        await fixture.step(to: .connecting(.resolving))
        await fixture.step(to: .connecting(.contacting))
        backend.advance()
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure?.reason, .serverTimeout)
        XCTAssertEqual(connection.state, .notConnected)
    }

    func testSessionEndingByItself() async throws {
        let home = try await fixture.add("Home")
        await fixture.connectFully(home)
        backend.fail(fixture.handle(home), with: .serverEndedSession, detail: "HALT")
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure, TunnelFailure(.serverEndedSession, detail: "HALT"))
        XCTAssertEqual(connection.state, .notConnected)
    }

    func testCancelledIsNoFailure() async throws {
        let home = try await fixture.add("Home")
        await fixture.connectFully(home)
        backend.fail(fixture.handle(home), with: .cancelled)
        await waitUntil("not connected") { connection.state == .notConnected }
        // Let the fetch of the last error finish.
        for _ in 0..<5 { await Task.yield() }
        XCTAssertNil(connection.failure)
    }

    func testStartRefusedBySystem() async throws {
        let home = try await fixture.add("Home")
        backend.nextStartError = NSError(domain: "Example", code: 7)
        await connection.connect(home.id)
        XCTAssertEqual(connection.failure, TunnelFailure(.other, detail: "Example 7"))
        XCTAssertEqual(connection.state, .notConnected)
        XCTAssertNil(connection.pendingProfileID)
    }

    func testReconnecting() async throws {
        let home = try await fixture.add("Home")
        connection.isVisible = true
        await fixture.connectFully(home)
        await waitUntil("connected since is known") { connection.details?.connectedSince != nil }
        let since = connection.details?.connectedSince
        backend.reconnect(fixture.handle(home))
        await waitUntil("reconnecting") { connection.state == .reconnecting }
        XCTAssertEqual(connection.primaryAction, .disconnect)
        await waitUntil("the step is seen") { connection.tunnelStatus?.step == .reconnecting }
        XCTAssertEqual(connection.details?.connectedSince, since)
        XCTAssertNotNil(connection.details?.tunnelAddressIPv4)
        await fixture.step(to: .connected)
    }

    func testSwitchingProfiles() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        await fixture.connectFully(home)
        XCTAssertEqual(connection.activeProfile, home)

        let connect = Task { await connection.connect(office.id) }
        await waitUntil("the first one stops") { store.status(of: home.id) == .disconnecting }
        XCTAssertEqual(store.lastUsedID, office.id)
        // The status area is about the one going down until it is down.
        XCTAssertEqual(connection.activeProfile, home)
        XCTAssertEqual(connection.state, .disconnecting)
        backend.advance()
        await connect.value
        await waitUntil("the second one connects") { store.status(of: office.id) == .connecting }
        XCTAssertEqual(store.status(of: home.id), .disconnected)
        XCTAssertEqual(store.activeProfileID, office.id)
        XCTAssertNil(connection.failure)
        for _ in 0..<4 { backend.advance() }
        await waitUntil("connected") { connection.state == .connected }
        XCTAssertEqual(connection.activeProfile, office)
    }

    func testActionOfEachProfile() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        connection.isVisible = true
        func assertActions(_ homeAction: ConnectionAction?, _ officeAction: ConnectionAction?,
                           _ message: String, line: UInt = #line) {
            XCTAssertEqual(connection.action(for: home.id), homeAction, "Home, \(message)", line: line)
            XCTAssertEqual(connection.action(for: office.id), officeAction, "Office, \(message)", line: line)
        }
        assertActions(.connect, .connect, "not connected")

        await connection.connect(home.id)
        await waitUntil("connecting") { connection.state == .connecting(.preparing) }
        assertActions(.cancel, .connect, "connecting")

        for _ in 0..<4 { backend.advance() }
        await waitUntil("connected") { connection.state == .connected }
        assertActions(.disconnect, .connect, "connected")

        backend.reconnect(fixture.handle(home))
        await waitUntil("reconnecting") { connection.state == .reconnecting }
        assertActions(.disconnect, .connect, "reconnecting")
        await fixture.step(to: .connected)

        let disconnect = Task { await connection.disconnect() }
        await waitUntil("disconnecting") { connection.state == .disconnecting }
        assertActions(nil, .connect, "disconnecting")
        await fixture.step(to: .notConnected)
        await disconnect.value
        assertActions(.connect, .connect, "disconnected")
    }

    func testActionWhilePendingBehindAnotherProfile() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        await fixture.connectFully(home)

        // Office is pending while Home is still being stopped first.
        let connect = Task { await connection.connect(office.id) }
        await waitUntil("the first one stops") { store.status(of: home.id) == .disconnecting }
        XCTAssertEqual(connection.pendingProfileID, office.id)
        XCTAssertEqual(connection.action(for: office.id), .cancel)
        XCTAssertNil(connection.action(for: home.id))
        backend.advance()
        await connect.value
        await waitUntil("the second one connects") { store.status(of: office.id) == .connecting }
        XCTAssertEqual(connection.action(for: office.id), .cancel)
        XCTAssertEqual(connection.action(for: home.id), .connect)
    }

    func testFollowsChangesMadeElsewhere() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        // Switched on in the system's settings: the app did not ask.
        try await backend.start(fixture.handle(office), signIn: nil)
        await waitUntil("connecting") { connection.state == .connecting(.preparing) }
        XCTAssertEqual(connection.activeProfile, office)
        XCTAssertEqual(store.lastUsedID, home.id)
        for _ in 0..<4 { backend.advance() }
        await waitUntil("connected") { connection.state == .connected }
        backend.stop(fixture.handle(office))
        await waitUntil("disconnecting") { connection.state == .disconnecting }
        backend.advance()
        await waitUntil("not connected") { connection.state == .notConnected }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertNil(connection.failure)
        XCTAssertEqual(connection.activeProfile, home)
    }

    func testSessionRunningAtLaunchIsShown() async throws {
        let home = try await fixture.add("Home")
        await fixture.connectFully(home)
        // The app starts again while the tunnel runs.
        let models = AppModels(backend: backend, secretStore: fixture.secrets, defaults: fixture.defaults,
                               snapshotURL: fixture.snapshotURL, pollInterval: .milliseconds(5))
        models.connection.isVisible = true
        XCTAssertEqual(models.connection.state, .notConnected)
        try await models.load()
        XCTAssertEqual(models.connection.state, .connected)
        XCTAssertEqual(models.connection.activeProfile, home)
        await waitUntil("details") { models.connection.details?.tunnelAddressIPv4 != nil }
        models.connection.isVisible = false
    }

    func testPollingStopsWhenHiddenOrInactive() async throws {
        let home = try await fixture.add("Home")
        connection.isVisible = true
        XCTAssertFalse(connection.isPolling)
        await fixture.connectFully(home)
        XCTAssertTrue(connection.isPolling)
        await waitUntil("polled") { backend.messageCount > 2 }

        connection.isVisible = false
        XCTAssertFalse(connection.isPolling)
        let count = backend.messageCount
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertLessThanOrEqual(backend.messageCount, count + 1)

        connection.isVisible = true
        XCTAssertTrue(connection.isPolling)
        let disconnect = Task { await connection.disconnect() }
        await waitUntil("disconnecting") { connection.state == .disconnecting }
        XCTAssertFalse(connection.isPolling)
        backend.advance()
        await disconnect.value
    }

    func testNothingRunsAfterRelease() async throws {
        let home = try await fixture.add("Home")
        fixture.connection.isVisible = true
        fixture.log.isVisible = true
        await fixture.connectFully(home)
        await waitUntil("polled") { backend.messageCount > 4 }

        weak let weakStore = fixture.models.store
        weak let weakConnection = fixture.models.connection
        weak let weakLog = fixture.models.log
        weak let weakSettings = fixture.models.settings
        fixture.models = nil
        await waitUntil("released") {
            weakStore == nil && weakConnection == nil && weakLog == nil && weakSettings == nil
        }
        // Give cancelled tasks a moment to unwind, then check that no messages follow.
        try await Task.sleep(for: .milliseconds(20))
        let count = backend.messageCount
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(backend.messageCount, count)
        await waitUntil("streams closed") { backend.openStreamCount == 0 }
    }

    func testStatesForPreviews() async throws {
        // Every state can be reached with a manual stand-in and no waiting on time.
        let home = try await fixture.add("Home")
        connection.isVisible = true
        await connection.connect(home.id)
        await waitUntil("preparing") { connection.tunnelStatus?.step == .preparing }
        for step in [ConnectingStep.resolving, .contacting, .authenticating] {
            await fixture.step(to: .connecting(step))
        }
        await fixture.step(to: .connected)
    }
}

final class FailureMappingTests: XCTestCase {
    func testTunnelFailures() {
        let failure = TunnelFailure(.authenticationRejected, detail: "AUTH_FAILED")
        XCTAssertEqual(FailureMapping.failure(fromDisconnectError: failure as NSError), failure)
        let wrapped = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: failure as NSError])
        XCTAssertEqual(FailureMapping.failure(fromDisconnectError: wrapped), failure)
        XCTAssertNil(FailureMapping.failure(fromDisconnectError: TunnelFailure(.cancelled) as NSError))
        XCTAssertNil(FailureMapping.failure(fromDisconnectError: nil))
    }

    func testSystemErrors() {
        func reason(_ code: Int) -> TunnelFailure.Reason? {
            FailureMapping.failure(fromDisconnectError: NSError(domain: "NEVPNConnectionErrorDomain", code: code))?.reason
        }
        XCTAssertEqual(reason(2), .networkUnavailable)
        XCTAssertEqual(reason(5), .serverNotResolved)
        XCTAssertEqual(reason(6), .serverTimeout)
        XCTAssertEqual(reason(8), .authenticationRejected)
        XCTAssertEqual(reason(9), .clientCertificateRejected)
        XCTAssertEqual(reason(10), .clientCertificateNotYetValid)
        XCTAssertEqual(reason(11), .clientCertificateExpired)
        XCTAssertEqual(reason(15), .tlsFailure)
        XCTAssertEqual(reason(16), .serverEndedSession)
        XCTAssertEqual(reason(17), .serverCertificateRejected)
        XCTAssertEqual(reason(12), .other)
        XCTAssertEqual(reason(999), .other)
        XCTAssertEqual(FailureMapping.failure(fromDisconnectError: NSError(domain: "Other", code: 3)),
                       TunnelFailure(.other, detail: "Other 3"))
    }

    func testStartErrors() {
        XCTAssertEqual(FailureMapping.failure(fromStartError: NSError(domain: "NEVPNErrorDomain", code: 2)),
                       TunnelFailure(.other, detail: "NEVPNErrorDomain 2"))
        XCTAssertEqual(FailureMapping.failure(fromStartError: TunnelFailure(.profileInvalid) as NSError).reason,
                       .profileInvalid)
    }

    func testSignInFailuresPassThrough() {
        for reason in [TunnelFailure.Reason.credentialsRequired, .credentialsRejected, .privateKeyPasswordRejected,
                       .unsupportedSignIn, .clientCertificateExpired, .clientCertificateNotYetValid] {
            let failure = TunnelFailure(reason, detail: "detail")
            XCTAssertEqual(FailureMapping.failure(fromDisconnectError: failure as NSError), failure)
            XCTAssertEqual(FailureMapping.failure(fromStartError: failure as NSError), failure)
        }
    }
}
