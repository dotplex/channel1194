import Bridge
import Foundation
import NetworkExtension
import XCTest

@testable import Shared
@testable import TunnelCore

final class EngineTests: XCTestCase {
    private var host: FakeHost!
    private var path: FakePathObserver!
    private var clients: Locked<[FakeClient]>!
    private var engine: TunnelEngine!
    private var store: InMemorySecretStore!
    private var profile: Profile!
    private var snapshotURL: URL!
    private var startResults: Locked<[(any Error)?]>!

    private let profileText = "client\nremote vpn.example.net 1194 udp\n"

    override func setUp() {
        super.setUp()
        host = FakeHost()
        path = FakePathObserver()
        clients = Locked([])
        store = InMemorySecretStore()
        profile = Profile(name: "Example", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP")
        try? store.setData(Data(profileText.utf8), for: profile.secretKey)
        snapshotURL = FileManager.default.temporaryDirectory.appendingPathComponent("engine-snapshot-\(UUID().uuidString)")
        startResults = Locked([])
        engine = makeEngine()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: snapshotURL)
        super.tearDown()
    }

    private func makeEngine(check: ProfileCheck = .usable(.nothing), stopGracePeriod: TimeInterval = 5,
                            firstConnectTimeout: TimeInterval = 60,
                            now: @escaping () -> Date = Date.init) -> TunnelEngine {
        let clients = self.clients!
        return TunnelEngine(host: host, pathObserver: path,
                            clientFactory: { configuration, delegate, queue in
                                let client = FakeClient(configuration: configuration, delegate: delegate, queue: queue)
                                clients.mutate { $0.append(client) }
                                return client
                            },
                            profileChecker: { _ in check },
                            stopGracePeriod: stopGracePeriod,
                            firstConnectTimeout: firstConnectTimeout,
                            now: now)
    }

    // MARK: Helpers

    private var client: FakeClient { clients.value[0] }

    /// Lets work queued on the engine's queue and the fakes' callbacks run.
    private func settle() {
        for _ in 0..<3 {
            engine.onQueue {}
            Thread.sleep(forTimeInterval: 0.01)
        }
        engine.onQueue {}
    }

    private func start(configuration: [String: Any]? = nil, signIn: SessionSignIn? = nil) {
        let results = startResults!
        engine.start(providerConfiguration: configuration ?? profile.providerConfiguration, secretStore: store,
                     signIn: signIn, guiVersion: "Example 1.0", logSnapshotURL: snapshotURL) { error in
            results.mutate { $0.append(error) }
        }
        settle()
    }

    private func send(_ name: String, info: String = "", error: Bool = false, fatal: Bool = false) {
        engine.onQueue { engine.sessionClient(didReceive: CoreEvent(name: name, info: info, isError: error, isFatal: fatal)) }
        settle()
    }

    @discardableResult
    private func establish(_ configuration: TunnelNetworkConfiguration = typicalConfiguration()) -> Bool? {
        let answer = Locked<Bool?>(nil)
        engine.onQueue {
            engine.sessionClient(establishWith: configuration) { value in answer.value = value }
        }
        settle()
        return answer.value
    }

    private func finish(_ end: SessionEnd) {
        engine.onQueue { engine.sessionClient(didFinishWith: end) }
        settle()
    }

    private func connect() {
        start()
        send("RESOLVE")
        send("WAIT")
        send("GET_CONFIG")
        XCTAssertEqual(establish(), true)
        send("CONNECTED")
    }

    private func stop() {
        let done = expectation(description: "stopped")
        engine.stop { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    private func reply(_ request: TunnelRequest) -> TunnelReply? {
        let result = Locked<Data?>(nil)
        let done = expectation(description: "reply")
        engine.handleAppMessage(request.encoded()) { data in
            result.value = data
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return result.value.flatMap(TunnelReply.decode)
    }

    private func status() -> TunnelStatus? {
        if case .status(let status) = reply(.status) { return status }
        return nil
    }

    private func startFailure() -> TunnelFailure? {
        XCTAssertEqual(startResults.value.count, 1, "start completes exactly once")
        return startResults.value.first.flatMap { $0 }.flatMap { TunnelFailure(error: $0) }
    }

    private func events() -> [String] {
        engine.logEntries.filter { $0.kind == .event }.map(\.text)
    }

    // MARK: Start

    func testStartBuildsTheConfiguration() {
        start()
        XCTAssertEqual(clients.value.count, 1)
        let configuration = client.configuration
        XCTAssertEqual(configuration.profile, profileText)
        XCTAssertEqual(configuration.guiVersion, "Example 1.0")
        XCTAssertEqual(configuration.hardwareAddressOverride, profile.deviceIdentifier)
        XCTAssertEqual(configuration.connectionTimeout, 0, "the core retries without limit")
        XCTAssertEqual(configuration.compressionMode, .asymmetric, "compression is accepted, never sent")
        XCTAssertFalse(configuration.allowNonPreferredDataCiphers, "no AES-CBC without a profile that names it")
        XCTAssertEqual(client.calls.value, [.connect])
        XCTAssertTrue(startResults.value.isEmpty, "not complete before connected")
        XCTAssertEqual(status()?.phase, .starting)
    }

    func testProfileThatNamesCBCGetsCBCOffered() {
        let text = profileText + "cipher AES-256-CBC\nauth SHA256\n"
        try? store.setData(Data(text.utf8), for: profile.secretKey)
        start()
        XCTAssertEqual(clients.value.count, 1)
        XCTAssertEqual(client.configuration.profile, text)
        XCTAssertTrue(client.configuration.allowNonPreferredDataCiphers)
        XCTAssertTrue(engine.logEntries.contains { $0.kind == .detail && $0.text.contains("AES-CBC") })
    }

    func testSuccessfulConnection() throws {
        connect()
        XCTAssertEqual(startResults.value.count, 1)
        XCTAssertNil(startResults.value[0])

        let settings = try XCTUnwrap(host.applied.value.first ?? nil)
        XCTAssertEqual(settings.tunnelRemoteAddress, "192.0.2.1")
        XCTAssertEqual(settings.ipv4Settings?.addresses, ["10.8.0.2"])
        XCTAssertEqual(settings.mtu, 1500)
        XCTAssertEqual(host.reasserting.value, [], "never reasserting on the first connection")
        XCTAssertEqual(host.readRequests.value, 1, "the packet loop runs")

        engine.onQueue {
            engine.sessionClient(didLog: "SSL Handshake: peer certificate: CN=server, 2048 bit RSA, cipher: TLS_AES_256_GCM_SHA384 TLSv1.3 Kx=any")
            engine.sessionClient(didLog: "SSL Handshake: peer certificate: CN=server, 2048 bit RSA, cipher: TLS_AES_256_GCM_SHA384 TLSv1.3 Kx=any")
        }
        XCTAssertEqual(events(), [
            "Connecting to vpn.example.net:1194 (UDP)",
            "Resolving server address",
            "Contacting the server",
            "Getting the configuration",
            "Tunnel address 10.8.0.2, fd00:8::2",
            "Connected",
            "TLS 1.3, TLS_AES_256_GCM_SHA384",
        ])
        XCTAssertTrue(engine.logEntries.contains { $0.kind == .detail && $0.text.hasPrefix("SSL Handshake") })

        client.info.value = SessionConnectionInfo(serverHost: "vpn.example.net", serverPort: "1194", serverProtocol: "UDPv4",
                                                  tunnelAddressIPv4: "10.8.0.2", tunnelAddressIPv6: "fd00:8::2")
        client.stats.value = SessionStatistics(bytesIn: 1000, bytesOut: 500)
        let status = try XCTUnwrap(status())
        XCTAssertEqual(status.phase, .running)
        XCTAssertEqual(status.step, .connected)
        XCTAssertNotNil(status.connectedSince)
        XCTAssertEqual(status.serverHost, "vpn.example.net")
        XCTAssertEqual(status.tunnelAddressIPv4, "10.8.0.2")
        XCTAssertEqual(status.tunnelAddressIPv6, "fd00:8::2")
        XCTAssertEqual(status.bytesReceived, 1000)
        XCTAssertEqual(status.bytesSent, 500)
        XCTAssertNil(status.lastFailure)
    }

    func testStatusFallsBackToAppliedAddresses() throws {
        connect()
        let status = try XCTUnwrap(status())
        XCTAssertEqual(status.tunnelAddressIPv4, "10.8.0.2")
        XCTAssertEqual(status.tunnelAddressIPv6, "fd00:8::2")
        XCTAssertEqual(status.serverHost, "vpn.example.net")
    }

    func testStartFailuresBeforeConnecting() {
        start(configuration: ["formatVersion": 1])
        XCTAssertEqual(startFailure()?.reason, .profileInvalid)
        XCTAssertTrue(clients.value.isEmpty)
        XCTAssertNotNil(LogSnapshot.read(from: snapshotURL), "the snapshot is written also for an early failure")

        tearDown()
        setUp()
        try? store.removeData(for: profile.secretKey)
        start()
        XCTAssertEqual(startFailure()?.reason, .profileNotFound)

        tearDown()
        setUp()
        engine = makeEngine(check: .invalid("bad option"))
        start()
        XCTAssertEqual(startFailure(), TunnelFailure(.profileInvalid, detail: "bad option"))

        tearDown()
        setUp()
        engine = makeEngine(check: .usable(SignInNeeds(userNameAndPassword: true)))
        start()
        XCTAssertEqual(startFailure(), TunnelFailure(.credentialsRequired, detail: "missing user name, password"))
        XCTAssertTrue(clients.value.isEmpty)
        XCTAssertTrue(events().contains("Sign-in values missing"))
    }

    func testCertificateOutsideItsValidityEndsTheStart() {
        let validity = CertificateValidity(notBefore: Date(timeIntervalSinceReferenceDate: 1_000_000),
                                           notAfter: Date(timeIntervalSinceReferenceDate: 2_000_000))
        profile.certificateValidity = validity
        let cases: [(TimeInterval, TunnelFailure.Reason, String)] = [
            (2_000_001, .clientCertificateExpired, "The client certificate has expired"),
            (999_999, .clientCertificateNotYetValid, "The client certificate is not valid yet"),
        ]
        for (time, reason, line) in cases {
            clients = Locked([])
            startResults = Locked([])
            // The profile also asks for a password nobody gave: the certificate comes first.
            engine = makeEngine(check: .usable(SignInNeeds(userNameAndPassword: true)),
                                now: { Date(timeIntervalSinceReferenceDate: time) })
            start()
            XCTAssertEqual(startFailure()?.reason, reason)
            XCTAssertTrue(clients.value.isEmpty, "no client is created")
            XCTAssertTrue(events().contains(line), "\(events())")
            XCTAssertTrue(host.cancelled.value.isEmpty, "a failed start is not cancelled")
        }

        // Valid at both ends; unknown dates are not checked.
        for (time, validity) in [(1_000_000, validity), (2_000_000, validity), (9_000_000, nil)] as [(TimeInterval, CertificateValidity?)] {
            profile.certificateValidity = validity
            clients = Locked([])
            startResults = Locked([])
            engine = makeEngine(now: { Date(timeIntervalSinceReferenceDate: time) })
            start()
            XCTAssertEqual(clients.value.count, 1, "started at \(time)")
            stop()
        }
    }

    func testSecondStartIsRefused() {
        start()
        let second = Locked<(any Error)?>(nil)
        engine.start(providerConfiguration: profile.providerConfiguration, secretStore: store, signIn: nil,
                     guiVersion: nil, logSnapshotURL: nil) { second.value = $0 }
        settle()
        XCTAssertNotNil(second.value)
        XCTAssertEqual(clients.value.count, 1)
    }

    func testFatalEventFailsTheStart() {
        start()
        send("RESOLVE")
        send("WAIT")
        send("AUTH_FAILED", info: "bad credentials", error: true, fatal: true)
        send("DISCONNECTED")
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure(), TunnelFailure(.authenticationRejected, detail: "AUTH_FAILED: bad credentials"))
        XCTAssertTrue(host.cancelled.value.isEmpty, "a failed start is not cancelled")
        XCTAssertEqual(status()?.phase, .ended)
        XCTAssertEqual(status()?.lastFailure?.reason, .authenticationRejected)
        XCTAssertTrue(events().contains("Sign-in rejected by the server"))
        XCTAssertTrue(path.stopped.value)
    }

    func testUnresolvableServer() {
        start()
        send("RESOLVE")
        send("TRANSPORT_ERROR", info: "DNS resolve error on 'vpn.example.net' for UDP session: Host not found", error: true)
        send("RECONNECTING")
        send("RESOLVE")
        send("TRANSPORT_ERROR", info: "DNS resolve error on 'vpn.example.net' for UDP session: Host not found", error: true)
        send("CONNECTION_TIMEOUT", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .serverNotResolved)
        XCTAssertTrue(host.reasserting.value.isEmpty, "no reasserting before the first connection")
    }

    func testSilentServer() {
        start()
        send("RESOLVE")
        send("WAIT")
        send("CONNECTION_TIMEOUT", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .serverTimeout)
    }

    func testNoNetworkAtStart() {
        start()
        path.report(NetworkPathState(isUsable: false))
        settle()
        XCTAssertFalse(client.calls.value.contains(.pause("network unavailable")), "no pause before the first connection")
        send("CONNECTION_TIMEOUT", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .networkUnavailable)
    }

    func testCoreRefusesTheProfile() {
        start()
        finish(SessionEnd(isError: true, label: "", message: "option_error: bad remote"))
        XCTAssertEqual(startFailure(), TunnelFailure(.profileInvalid, detail: "option_error: bad remote"))
    }

    func testSessionEndWithErrorLabel() {
        start()
        send("RESOLVE")
        finish(SessionEnd(isError: true, label: "NETWORK_UNAVAILABLE", message: "Network Unavailable"))
        XCTAssertEqual(startFailure()?.reason, .networkUnavailable)
    }

    func testRefusedSettings() {
        start()
        host.applyError.value = NSError(domain: "NEVPNErrorDomain", code: 1)
        XCTAssertEqual(establish(), false)
        XCTAssertEqual(host.readRequests.value, 0)
        send("TUN_SETUP_FAILED", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .unsupportedServerConfiguration)
        XCTAssertTrue(startFailure()?.detail?.hasPrefix("network settings refused") ?? false)
    }

    func testLayer2IsRefused() {
        start()
        var configuration = typicalConfiguration()
        configuration.layer = 2
        XCTAssertEqual(establish(configuration), false)
        XCTAssertTrue(host.applied.value.isEmpty)
        send("TUN_SETUP_FAILED", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .unsupportedServerConfiguration)
        XCTAssertTrue(startFailure()?.detail?.contains("layer 2") ?? false, "the first failure wins")
    }

    // MARK: First-connect timeout

    /// Waits on the test thread while the engine's timers run.
    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
        settle()
    }

    func testFirstConnectTimeoutWithoutAnswer() {
        engine = makeEngine(firstConnectTimeout: 0.2)
        start()
        send("RESOLVE")
        send("WAIT")
        pause(0.4)
        XCTAssertEqual(client.calls.value, [.connect, .stop])
        XCTAssertEqual(startFailure()?.reason, .serverTimeout)
        XCTAssertTrue(events().contains("No answer from the server"))
        XCTAssertTrue(host.cancelled.value.isEmpty)
        XCTAssertEqual(status()?.phase, .ended)
        XCTAssertNotNil(LogSnapshot.read(from: snapshotURL))
    }

    func testFirstConnectTimeoutAfterResolveErrors() {
        engine = makeEngine(firstConnectTimeout: 0.2)
        start()
        send("RESOLVE")
        send("TRANSPORT_ERROR", info: "DNS resolve error on 'vpn.example.net' for UDP session: Host not found", error: true)
        pause(0.4)
        XCTAssertEqual(startFailure()?.reason, .serverNotResolved)
        XCTAssertTrue(events().contains("Server name could not be resolved"))
    }

    func testFirstConnectTimeoutWithoutNetwork() {
        engine = makeEngine(firstConnectTimeout: 0.2)
        start()
        path.report(NetworkPathState(isUsable: false))
        pause(0.4)
        XCTAssertEqual(startFailure()?.reason, .networkUnavailable)
        XCTAssertTrue(events().contains("No network"))
    }

    func testFirstConnectTimeoutWithHangingClient() {
        engine = makeEngine(stopGracePeriod: 0.2, firstConnectTimeout: 0.2)
        start()
        client.finishesOnStop.value = false
        send("WAIT")
        pause(0.7)
        XCTAssertEqual(startFailure()?.reason, .serverTimeout)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startResults.value.count, 1)
    }

    func testFirstConnectTimeoutDoesNotFireAfterConnected() {
        // Long enough for connect() to finish first, also on a busy machine.
        engine = makeEngine(firstConnectTimeout: 1.5)
        connect()
        pause(2)
        XCTAssertEqual(client.calls.value, [.connect])
        XCTAssertEqual(startResults.value.count, 1)
        XCTAssertNil(startResults.value[0])
        XCTAssertEqual(status()?.phase, .running)
    }

    func testFirstConnectTimeoutCancelledByStop() {
        engine = makeEngine(firstConnectTimeout: 0.3)
        start()
        stop()
        pause(0.5)
        XCTAssertEqual(startFailure()?.reason, .cancelled)
        XCTAssertNil(status()?.lastFailure)
        XCTAssertEqual(client.calls.value.filter { $0 == .stop }.count, 1)
    }

    func testFirstConnectTimeoutCancelledByFatalEvent() {
        engine = makeEngine(firstConnectTimeout: 0.2)
        start()
        send("WAIT")
        send("AUTH_FAILED", info: "bad credentials", error: true, fatal: true)
        pause(0.4)
        XCTAssertFalse(client.calls.value.contains(.stop))
        XCTAssertTrue(startResults.value.isEmpty, "the start waits for the session's end")
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .authenticationRejected)
        XCTAssertFalse(events().contains("No answer from the server"))
    }

    func testLongOutageAfterConnectedKeepsTheTunnel() {
        engine = makeEngine(firstConnectTimeout: 1.5)
        connect()
        for _ in 0..<5 {
            send("TRANSPORT_ERROR", info: "transport error", error: true)
            send("RECONNECTING")
            send("RESOLVE")
            send("WAIT")
        }
        pause(2)
        XCTAssertEqual(host.reasserting.value.last, true)
        XCTAssertTrue(host.cancelled.value.isEmpty)
        XCTAssertFalse(client.calls.value.contains(.stop))
        XCTAssertEqual(status()?.phase, .running)
        XCTAssertEqual(status()?.step, .reconnecting)
        XCTAssertEqual(startResults.value.count, 1)
    }

    // MARK: Reconnect

    func testReconnectWithSameSettings() {
        connect()
        send("TRANSPORT_ERROR", info: "transport error", error: true)
        XCTAssertEqual(host.reasserting.value, [true])
        XCTAssertEqual(status()?.step, .reconnecting)
        send("RECONNECTING")
        engine.onQueue { engine.sessionClient(didTearDownDisconnecting: false) }
        XCTAssertEqual(establish(), true)
        XCTAssertEqual(host.applied.value.count, 1, "the same settings are not applied again")
        send("CONNECTED")
        XCTAssertEqual(host.reasserting.value, [true, false])
        XCTAssertEqual(host.readRequests.value, 1, "one read loop only")
        XCTAssertEqual(startResults.value.count, 1)
        XCTAssertTrue(host.cancelled.value.isEmpty)
    }

    func testReconnectWithNewSettings() throws {
        connect()
        send("RECONNECTING")
        var configuration = typicalConfiguration()
        configuration.addresses[0].address = "10.8.0.9"
        XCTAssertEqual(establish(configuration), true)
        XCTAssertEqual(host.applied.value.count, 2)
        XCTAssertEqual(try XCTUnwrap(host.applied.value.last ?? nil).ipv4Settings?.addresses, ["10.8.0.9"])
        send("CONNECTED")
        XCTAssertEqual(host.reasserting.value, [true, false])
    }

    // MARK: Packets

    func testPacketsFlowBothWays() {
        connect()
        let packet = Data([0x45, 0, 0, 20])
        XCTAssertTrue(host.deliver([packet, packet], protocols: [NSNumber(value: AF_INET), NSNumber(value: AF_INET6)]))
        settle()
        XCTAssertEqual(client.written.value.count, 1)
        XCTAssertEqual(client.written.value.first?.packets.count, 2)
        XCTAssertEqual(host.readRequests.value, 2, "the loop reads again")

        engine.onQueue { engine.sessionClient(didReceivePackets: [packet], protocols: [NSNumber(value: AF_INET)]) }
        XCTAssertEqual(host.written.value.count, 1)
        XCTAssertEqual(host.written.value.first?.packets, [packet])
    }

    func testBlockedFamilyIsDropped() {
        start()
        var configuration = typicalConfiguration()
        configuration.addresses.removeAll { $0.isIPv6 }
        configuration.allowIPv6 = false
        XCTAssertEqual(establish(configuration), true)
        send("CONNECTED")
        let packet = Data([0x60])
        host.deliver([packet, packet, packet],
                     protocols: [NSNumber(value: AF_INET6), NSNumber(value: AF_INET), NSNumber(value: AF_INET6)])
        settle()
        XCTAssertEqual(client.written.value.first?.protocols, [NSNumber(value: AF_INET)])
        host.deliver([packet], protocols: [NSNumber(value: AF_INET6)])
        settle()
        XCTAssertEqual(client.written.value.count, 1, "nothing left to write")
    }

    func testReadLoopStopsWithTheSession() {
        connect()
        engine.onQueue { engine.sessionClient(didTearDownDisconnecting: true) }
        host.deliver([Data([1])], protocols: [NSNumber(value: AF_INET)])
        settle()
        XCTAssertTrue(client.written.value.isEmpty)
        XCTAssertEqual(host.readRequests.value, 1, "no further read")
    }

    // MARK: Stop

    func testStopAfterConnected() throws {
        connect()
        stop()
        XCTAssertEqual(client.calls.value.last, .stop)
        XCTAssertTrue(host.cancelled.value.isEmpty)
        XCTAssertEqual(status()?.phase, .ended)
        XCTAssertNil(status()?.lastFailure)
        let snapshot = try XCTUnwrap(LogSnapshot.read(from: snapshotURL))
        XCTAssertEqual(snapshot.profileName, "Example")
        XCTAssertTrue(snapshot.entries.contains { $0.text == "Connected" })
        XCTAssertTrue(snapshot.entries.contains { $0.text == "Disconnecting" })
        // Stopping again is harmless.
        stop()
        XCTAssertEqual(client.calls.value.filter { $0 == .stop }.count, 1)
    }

    func testStopBeforeConnected() {
        start()
        send("RESOLVE")
        stop()
        XCTAssertEqual(startFailure()?.reason, .cancelled)
        XCTAssertNotNil(LogSnapshot.read(from: snapshotURL))
    }

    func testStopTwiceWhileStopping() {
        connect()
        client.finishesOnStop.value = false
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        engine.stop { first.fulfill() }
        engine.stop { second.fulfill() }
        settle()
        finish(SessionEnd(isError: false))
        wait(for: [first, second], timeout: 5)
    }

    func testStopWithoutStart() {
        stop()
        XCTAssertTrue(clients.value.isEmpty)
    }

    func testStopCompletesWhenTheSessionHangs() {
        engine = makeEngine(stopGracePeriod: 0.2)
        connect()
        client.finishesOnStop.value = false
        let done = expectation(description: "stopped")
        engine.stop { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertNotNil(LogSnapshot.read(from: snapshotURL))
        finish(SessionEnd(isError: false))
        XCTAssertTrue(host.cancelled.value.isEmpty, "a late end changes nothing")
    }

    // MARK: Failure after start

    func testFailureAfterStartCancelsTheTunnel() {
        connect()
        let url = snapshotURL!
        let snapshotExisted = Locked(false)
        host.onCancel.value = { snapshotExisted.value = LogSnapshot.read(from: url) != nil }
        send("CLIENT_HALT", info: "server shutting down", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(host.cancelled.value.count, 1)
        let failure = host.cancelled.value.first.flatMap { $0 }.flatMap { TunnelFailure(error: $0) }
        XCTAssertEqual(failure?.reason, .serverEndedSession)
        XCTAssertTrue(snapshotExisted.value, "the snapshot is written before the tunnel is cancelled")
        XCTAssertEqual(startResults.value.count, 1)
    }

    func testSessionEndingByItselfCancelsTheTunnel() {
        connect()
        finish(SessionEnd(isError: false))
        XCTAssertEqual(host.cancelled.value.count, 1)
        XCTAssertEqual(host.cancelled.value.first.flatMap { $0 }.flatMap { TunnelFailure(error: $0) }?.reason, .other)
    }

    // MARK: Sleep, wake and network

    func testSleepAndWake() {
        connect()
        let slept = expectation(description: "slept")
        engine.sleep { slept.fulfill() }
        wait(for: [slept], timeout: 5)
        XCTAssertEqual(client.calls.value.last, .pause("sleep"))
        engine.wake()
        settle()
        XCTAssertEqual(client.calls.value.last, .resume)
        engine.wake()
        settle()
        XCTAssertEqual(client.calls.value.filter { $0 == .resume }.count, 1)
    }

    func testNetworkLossAndReturn() {
        connect()
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        settle()
        XCTAssertEqual(client.calls.value, [.connect], "the first report changes nothing")
        path.report(NetworkPathState(isUsable: false))
        settle()
        XCTAssertEqual(client.calls.value.last, .pause("network unavailable"))
        send("PAUSE", info: "network unavailable")
        XCTAssertEqual(host.reasserting.value, [true])
        path.report(NetworkPathState(isUsable: false))
        settle()
        XCTAssertEqual(client.calls.value.filter { $0 == .pause("network unavailable") }.count, 1)
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        settle()
        XCTAssertEqual(client.calls.value.last, .resume)
    }

    func testInterfaceChangeReconnects() {
        connect()
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        settle()
        XCTAssertEqual(client.calls.value, [.connect])
        path.report(NetworkPathState(isUsable: true, interfaceName: "en1"))
        settle()
        XCTAssertEqual(client.calls.value.last, .reconnect(0))
        XCTAssertTrue(events().contains("Network changed, reconnecting"))
    }

    func testNetworkLossDuringSleepResumesOnlyWhenBothEnd() {
        connect()
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        let slept = expectation(description: "slept")
        engine.sleep { slept.fulfill() }
        wait(for: [slept], timeout: 5)
        path.report(NetworkPathState(isUsable: false))
        settle()
        path.report(NetworkPathState(isUsable: true, interfaceName: "en0"))
        settle()
        XCTAssertFalse(client.calls.value.contains(.resume), "still asleep")
        engine.wake()
        settle()
        XCTAssertEqual(client.calls.value.filter { $0 == .resume }.count, 1)
    }

    // MARK: Sign-in

    private let userAndPassword = SignInNeeds(userNameAndPassword: true)

    private func storeCredentials(_ credentials: StoredCredentials) {
        XCTAssertNoThrow(try store.setData(credentials.encoded(), for: profile.credentialsKey))
    }

    /// Starts with `needs` and returns the configuration the client got, or nil without one.
    private func startWith(_ needs: SignInNeeds, signIn: SessionSignIn?) -> TunnelConfiguration? {
        engine = makeEngine(check: .usable(needs))
        start(signIn: signIn)
        return clients.value.first?.configuration
    }

    /// The text of every log entry, to check that no value reached the log.
    private func logText() -> String {
        engine.logEntries.map(\.text).joined(separator: "\n")
    }

    func testNothingNeededPassesNoValues() throws {
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw", privateKeyPassword: "kept-key"))
        let configuration = try XCTUnwrap(startWith(.nothing, signIn: SessionSignIn(userName: "u", password: "p",
                                                                                     staticChallengeResponse: "r",
                                                                                     privateKeyPassword: "k")))
        XCTAssertNil(configuration.username)
        XCTAssertNil(configuration.password)
        XCTAssertNil(configuration.staticChallengeResponse)
        XCTAssertNil(configuration.privateKeyPassword)
    }

    func testUserNameAndPasswordFromTheStart() throws {
        let configuration = try XCTUnwrap(startWith(userAndPassword, signIn: SessionSignIn(userName: "alice", password: "secret-pw",
                                                                                           staticChallengeResponse: "r",
                                                                                           privateKeyPassword: "k")))
        XCTAssertEqual(configuration.username, "alice")
        XCTAssertEqual(configuration.password, "secret-pw")
        XCTAssertNil(configuration.staticChallengeResponse, "no challenge in the profile")
        XCTAssertNil(configuration.privateKeyPassword, "no encrypted key in the profile")
        XCTAssertFalse(logText().contains("secret-pw"))
    }

    func testStartValuesWinOverStoredOnes() throws {
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw", privateKeyPassword: "kept-key"))
        let needs = SignInNeeds(userNameAndPassword: true, privateKeyPassword: true)
        let configuration = try XCTUnwrap(startWith(needs, signIn: SessionSignIn(userName: "alice", password: "given-pw",
                                                                                 privateKeyPassword: "given-key")))
        XCTAssertEqual(configuration.username, "alice")
        XCTAssertEqual(configuration.password, "given-pw")
        XCTAssertEqual(configuration.privateKeyPassword, "given-key")
    }

    func testStoredValuesFillWhatTheStartLacks() throws {
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw", privateKeyPassword: "kept-key"))
        let needs = SignInNeeds(userNameAndPassword: true, privateKeyPassword: true)
        let configuration = try XCTUnwrap(startWith(needs, signIn: nil))
        XCTAssertEqual(configuration.username, "kept")
        XCTAssertEqual(configuration.password, "kept-pw")
        XCTAssertEqual(configuration.privateKeyPassword, "kept-key")
        XCTAssertFalse(logText().contains("kept-pw"))
        XCTAssertFalse(logText().contains("kept-key"))

        tearDown()
        setUp()
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw"))
        let mixed = try XCTUnwrap(startWith(userAndPassword, signIn: SessionSignIn(password: "", staticChallengeResponse: "r")))
        XCTAssertEqual(mixed.username, "kept")
        XCTAssertEqual(mixed.password, "kept-pw", "an empty value counts as missing")
    }

    func testEachMissingValueEndsTheStart() {
        let cases: [(SignInNeeds, SessionSignIn?, StoredCredentials?, String)] = [
            (userAndPassword, SessionSignIn(password: "p"), nil, "missing user name"),
            (userAndPassword, SessionSignIn(userName: "u"), nil, "missing password"),
            (userAndPassword, SessionSignIn(userName: "u", password: ""), nil, "missing password"),
            (userAndPassword, nil, StoredCredentials(userName: "u"), "missing password"),
            (SignInNeeds(userNameAndPassword: true, staticChallenge: true), SessionSignIn(userName: "u", password: "p"), nil,
             "missing challenge answer"),
            (SignInNeeds(privateKeyPassword: true), SessionSignIn(userName: "u", password: "p"), nil,
             "missing private key password"),
            (SignInNeeds(privateKeyPassword: true), nil, StoredCredentials(userName: "u", password: "p"),
             "missing private key password"),
            (SignInNeeds(userNameAndPassword: true, staticChallenge: true, privateKeyPassword: true), nil, nil,
             "missing user name, password, challenge answer, private key password"),
        ]
        for (index, (needs, signIn, stored, detail)) in cases.enumerated() {
            tearDown()
            setUp()
            if let stored { storeCredentials(stored) }
            XCTAssertNil(startWith(needs, signIn: signIn), "case \(index): no client")
            XCTAssertEqual(startFailure(), TunnelFailure(.credentialsRequired, detail: detail), "case \(index)")
            XCTAssertTrue(logText().contains("Cannot start: \(detail)"), "case \(index): the log names what is missing")
        }
    }

    func testLockedUserNameNeedsNoUserName() throws {
        let needs = SignInNeeds(userNameAndPassword: true, lockedUserName: "fixed")
        let configuration = try XCTUnwrap(startWith(needs, signIn: SessionSignIn(password: "p")))
        XCTAssertEqual(configuration.username, "fixed", "the locked user name is passed as it is")
        XCTAssertEqual(configuration.password, "p")

        tearDown()
        setUp()
        let ignoringGiven = try XCTUnwrap(startWith(needs, signIn: SessionSignIn(userName: "other", password: "p")))
        XCTAssertEqual(ignoringGiven.username, "fixed", "the profile's user name counts")
    }

    func testChallengeAnswerComesFromTheStartOnly() throws {
        let needs = SignInNeeds(userNameAndPassword: true, staticChallenge: true)
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw"))
        let configuration = try XCTUnwrap(startWith(needs, signIn: SessionSignIn(staticChallengeResponse: "123456")))
        XCTAssertEqual(configuration.username, "kept")
        XCTAssertEqual(configuration.password, "kept-pw")
        XCTAssertEqual(configuration.staticChallengeResponse, "123456")
        XCTAssertFalse(logText().contains("123456"))

        // StoredCredentials has no place for an answer; a start without one fails, whatever
        // is stored.
        tearDown()
        setUp()
        storeCredentials(StoredCredentials(userName: "kept", password: "kept-pw", privateKeyPassword: "123456"))
        XCTAssertNil(startWith(needs, signIn: nil))
        XCTAssertEqual(startFailure(), TunnelFailure(.credentialsRequired, detail: "missing challenge answer"))
    }

    func testDamagedStoredCredentialsCountAsNone() {
        XCTAssertNoThrow(try store.setData(Data("garbage".utf8), for: profile.credentialsKey))
        XCTAssertNil(startWith(userAndPassword, signIn: nil))
        XCTAssertEqual(startFailure()?.reason, .credentialsRequired)
        XCTAssertTrue(logText().contains("The stored credentials cannot be read"))
    }

    func testRejectedCredentialsAfterSendingThem() {
        XCTAssertNotNil(startWith(userAndPassword, signIn: SessionSignIn(userName: "u", password: "p")))
        send("RESOLVE")
        send("WAIT")
        send("AUTH_FAILED", info: "bad credentials", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure(), TunnelFailure(.credentialsRejected, detail: "AUTH_FAILED: bad credentials"))
        XCTAssertTrue(events().contains("User name, password or challenge answer rejected by the server"))
    }

    func testNoSharedCipherIsNoRejectedPassword() {
        XCTAssertNotNil(startWith(userAndPassword, signIn: SessionSignIn(userName: "u", password: "p")))
        send("WAIT")
        send("AUTH_FAILED", info: "Data channel cipher negotiation failed (no shared cipher)", error: true, fatal: true)
        finish(SessionEnd(isError: false))
        XCTAssertEqual(startFailure()?.reason, .unsupportedServerConfiguration)
        XCTAssertTrue(events().contains("No data-channel cipher in common with the server"))
    }

    func testWrongPrivateKeyPasswordAtSessionEnd() {
        XCTAssertNotNil(startWith(SignInNeeds(privateKeyPassword: true), signIn: SessionSignIn(privateKeyPassword: "k")))
        finish(SessionEnd(isError: true, label: "",
                          message: "PKey::parse_pem: error in private key:: error:1C800064:Provider routines::bad decrypt"))
        XCTAssertEqual(startFailure()?.reason, .privateKeyPasswordRejected)
        XCTAssertTrue(events().contains("The private key password was not accepted"))
    }

    func testAskpassIsIgnoredByTheCore() throws {
        let text = "client\naskpass\nremote vpn.example.net 1194 udp"
        try store.setData(Data(text.utf8), for: profile.secretKey)
        start()
        XCTAssertEqual(client.configuration.profile, text + "\nignore-unknown-option askpass\n")
        XCTAssertEqual(try store.data(for: profile.secretKey), Data(text.utf8), "the stored text is unchanged")
    }

    func testIgnoredDirectivesAreNamedInTheLog() throws {
        let text = "client\nlog vpn.log\nremote vpn.example.net 1194 udp\ndaemon\naskpass\n"
        try store.setData(Data(text.utf8), for: profile.secretKey)
        start()
        XCTAssertEqual(client.configuration.profile, text + "ignore-unknown-option log daemon askpass\n")
        XCTAssertEqual(engine.logEntries.filter { $0.text.hasPrefix("Profile lines") }.map(\.text),
                       ["Profile lines that do not apply here are ignored: log, daemon, askpass"])
    }

    // MARK: Messages

    func testLogPages() throws {
        connect()
        engine.onQueue {
            for index in 0..<450 { engine.sessionClient(didLog: "line \(index)") }
        }
        var after: UInt64 = 0
        var sequences: [UInt64] = []
        var sessionIDs = Set<UUID>()
        while true {
            guard case .log(let page) = reply(.log(after: after)) else { return XCTFail("no log page") }
            XCTAssertLessThanOrEqual(page.entries.count, LogPage.maximumEntries)
            sequences += page.entries.map(\.sequence)
            sessionIDs.insert(page.sessionID)
            after = page.nextAfter
            if !page.hasMore { break }
        }
        XCTAssertEqual(sessionIDs.count, 1)
        XCTAssertEqual(sequences, sequences.sorted())
        XCTAssertEqual(Set(sequences).count, sequences.count)
        XCTAssertEqual(sequences.count, engine.logEntries.count)

        guard case .log(let empty) = reply(.log(after: after)) else { return XCTFail("no log page") }
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertEqual(empty.nextAfter, after)
    }

    func testUnsupportedAndGarbledMessages() throws {
        start()
        struct Future: Codable { var kind: String }
        let future = try VersionedCoding.encode(Future(kind: "traffic"), version: tunnelMessageVersion + 1)
        let answer = Locked<Data?>(nil)
        let done = expectation(description: "replies")
        done.expectedFulfillmentCount = 2
        engine.handleAppMessage(future) { answer.value = $0; done.fulfill() }
        let garbled = Locked<Data?>(Data([1]))
        engine.handleAppMessage(Data("garbage".utf8)) { garbled.value = $0; done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(answer.value.flatMap(TunnelReply.decode), .unsupported(supportedVersion: tunnelMessageVersion))
        XCTAssertNil(garbled.value)
    }
}
