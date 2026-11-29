import Foundation
import XCTest

@testable import AppCore
@testable import Shared

@MainActor
final class SettingsModelTests: XCTestCase {
    private var fixture: Fixture!

    override func setUp() async throws {
        fixture = Fixture()
    }

    override func tearDown() async throws {
        fixture.tearDown()
        fixture = nil
    }

    private var settings: SettingsModel { fixture.settings }
    private var store: ProfileStore { fixture.store }

    private func onDemandFlags() async throws -> [UUID: Bool] {
        let configurations = try await fixture.backend.loadConfigurations()
        return Dictionary(uniqueKeysWithValues: configurations.map { ($0.profileID!, $0.isOnDemandEnabled) })
    }

    private func assertFlags(_ expected: [UUID: Bool], file: StaticString = #filePath, line: UInt = #line) async throws {
        let flags = try await onDemandFlags()
        XCTAssertEqual(flags, expected, file: file, line: line)
    }

    func testAppliedToTheProfileUsedLast() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        XCTAssertFalse(settings.connectOnDemand)

        settings.connectOnDemand = true
        await settings.apply()
        try await assertFlags([home.id: true, office.id: false])
        XCTAssertTrue(fixture.defaults.bool(forKey: SettingsModel.connectOnDemandKey))
        XCTAssertNil(settings.lastApplyError)
        // A connect rule for every network starts the session at once.
        await waitUntil("on-demand connects") { store.status(of: home.id) == .connecting }

        store.markUsed(office.id)
        await settings.apply()
        try await assertFlags([home.id: false, office.id: true])

        settings.connectOnDemand = false
        await settings.apply()
        try await assertFlags([home.id: false, office.id: false])
    }

    func testStoredFlagIsRead() async throws {
        fixture.defaults.set(true, forKey: SettingsModel.connectOnDemandKey)
        let other = SettingsModel(store: store, defaults: fixture.defaults)
        XCTAssertTrue(other.connectOnDemand)
    }

    func testDeletingTheProfileUsedLastMovesIt() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        store.markUsed(office.id)
        settings.connectOnDemand = true
        await settings.apply()
        await waitUntil("on-demand connects") { store.status(of: office.id) == .connecting }

        let delete = Task { try await store.delete(office.id) }
        await waitUntil("stopping") { store.status(of: office.id) == .disconnecting }
        fixture.backend.advance()
        try await delete.value
        await settings.apply()
        try await assertFlags([home.id: true])
    }

    func testDisconnectTurnsOnDemandOffUntilTheNextConnect() async throws {
        let home = try await fixture.add("Home")
        settings.connectOnDemand = true
        await settings.apply()
        await waitUntil("on-demand connects") { store.status(of: home.id) == .connecting }
        for _ in 0..<4 { fixture.backend.advance() }
        await waitUntil("connected") { fixture.connection.state == .connected }

        let disconnect = Task { await fixture.connection.disconnect() }
        await waitUntil("disconnecting") { fixture.connection.state == .disconnecting }
        fixture.backend.advance()
        await disconnect.value
        try await assertFlags([home.id: false])
        XCTAssertTrue(settings.connectOnDemand)
        XCTAssertNil(fixture.connection.failure)

        await fixture.connection.connect()
        try await assertFlags([home.id: true])
        await waitUntil("connecting") { store.status(of: home.id) == .connecting }
    }

    func testNotAppliedToAProfileThatAsksAtEveryConnect() async throws {
        let challenge = SignInRequirements(userNameAndPassword: true, staticChallenge: StaticChallenge(text: "Code", echo: true))
        let home = try await fixture.add("Home", signIn: challenge,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        settings.connectOnDemand = true
        await settings.apply()
        try await assertFlags([home.id: false])
        XCTAssertEqual(settings.onDemandRestriction, OnDemandRestriction(profileID: home.id, reason: .inputAtEveryConnect))
        XCTAssertTrue(settings.connectOnDemand)
        XCTAssertTrue(fixture.defaults.bool(forKey: SettingsModel.connectOnDemandKey))
        XCTAssertEqual(store.status(of: home.id), .disconnected)

        // A password that may not be saved is asked at every connect too.
        let noSave = SignInRequirements(clientCertificate: true, privateKeyPassword: true, allowsPasswordSave: false)
        let office = try await fixture.add("Office", signIn: noSave)
        store.markUsed(office.id)
        await settings.apply()
        try await assertFlags([home.id: false, office.id: false])
        XCTAssertEqual(settings.onDemandRestriction, OnDemandRestriction(profileID: office.id, reason: .inputAtEveryConnect))
    }

    func testAppliedOnceTheValuesAreStored() async throws {
        let userPass = SignInRequirements(clientCertificate: true, userNameAndPassword: true)
        let home = try await fixture.add("Home", signIn: userPass, credentials: StoredCredentials(userName: "jane"))
        // The fact is known whatever the flag.
        await settings.apply()
        XCTAssertEqual(settings.onDemandRestriction, OnDemandRestriction(profileID: home.id, reason: .credentialsNotStored))

        settings.connectOnDemand = true
        await settings.apply()
        try await assertFlags([home.id: false])

        try store.setCredentials(StoredCredentials(userName: "jane", password: "secret"), for: home.id)
        await waitUntil("applied again") { settings.onDemandRestriction == nil && store.isOnDemandEnabled(home.id) }
        try await assertFlags([home.id: true])
        await waitUntil("on-demand connects") { store.status(of: home.id) == .connecting }

        try store.setCredentials(StoredCredentials(userName: "jane"), for: home.id)
        await waitUntil("withdrawn") { settings.onDemandRestriction != nil && !store.isOnDemandEnabled(home.id) }
        XCTAssertEqual(settings.onDemandRestriction?.reason, .credentialsNotStored)
        try await assertFlags([home.id: false])
        XCTAssertTrue(settings.connectOnDemand)
    }

    func testAppliedToProfilesThatAskForNothingOrHaveEverything() async throws {
        let keyPassword = SignInRequirements(clientCertificate: true, privateKeyPassword: true)
        let home = try await fixture.add("Home", signIn: keyPassword, credentials: StoredCredentials(privateKeyPassword: "key"))
        let fixed = SignInRequirements(userNameAndPassword: true, lockedUserName: "fixed")
        let office = try await fixture.add("Office", signIn: fixed, credentials: StoredCredentials(password: "secret"))
        settings.connectOnDemand = true
        await settings.apply()
        XCTAssertNil(settings.onDemandRestriction)
        try await assertFlags([home.id: true, office.id: false])
        store.markUsed(office.id)
        await settings.apply()
        XCTAssertNil(settings.onDemandRestriction)
        try await assertFlags([home.id: false, office.id: true])
    }
}

@MainActor
final class LogModelTests: XCTestCase {
    private var fixture: Fixture!

    override func setUp() async throws {
        fixture = Fixture()
    }

    override func tearDown() async throws {
        fixture.tearDown()
        fixture = nil
    }

    private var log: LogModel { fixture.log }

    func testNothing() async throws {
        try await fixture.store.reload()
        await log.refresh()
        XCTAssertEqual(log.source, .none)
        XCTAssertNil(log.header)
        XCTAssertEqual(log.lines, [])
    }

    func testSnapshotWhenNoSessionIsActive() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 700_000_000)
        try LogSnapshot(profileName: "Home", sessionStart: start, entries: [
            LogEntry(sequence: 1, date: start, kind: .event, text: "Connecting"),
            LogEntry(sequence: 2, date: start, kind: .detail, text: "Event RESOLVE"),
            LogEntry(sequence: 3, date: start, kind: .event, text: "Disconnected"),
        ]).write(to: fixture.snapshotURL)
        log.isVisible = true
        XCTAssertEqual(log.source, .lastSession)
        XCTAssertEqual(log.header, LogModel.Header(profileName: "Home", sessionStart: start))
        XCTAssertEqual(log.lines.map(\.text), ["Connecting", "Disconnected"])
        XCTAssertEqual(log.lines.map(\.id), [1, 3])
        XCTAssertFalse(log.isFollowing)
    }

    func testLiveSessionIsFollowedAndPaged() async throws {
        let home = try await fixture.add("Home")
        log.isVisible = true
        await fixture.connectFully(home)
        await waitUntil("following") { log.lines.last?.text == "Connected" }
        XCTAssertTrue(log.isFollowing)
        XCTAssertEqual(log.source, .live)
        XCTAssertEqual(log.header?.profileName, "Home")
        XCTAssertEqual(log.lines.first?.text, "Connecting to vpn.example.net:1194 (UDP)")
        XCTAssertEqual(log.lines.map(\.text), [
            "Connecting to vpn.example.net:1194 (UDP)", "Resolving server address", "Contacting the server",
            "TLS 1.3, TLS_AES_256_GCM_SHA384", "Getting the configuration",
            "Tunnel address \(StandInVPNBackend.tunnelAddressIPv4), \(StandInVPNBackend.tunnelAddressIPv6)", "Connected",
        ])

        // More than one page: 60 reconnects add 240 entries, 120 of them readable.
        let handle = fixture.handle(home)
        for _ in 0..<60 {
            fixture.backend.reconnect(handle)
            fixture.backend.advance()
        }
        await waitUntil("all pages read") { log.lines.count == 7 + 120 }
        XCTAssertEqual(log.lines.map(\.id), log.lines.map(\.id).sorted())
        XCTAssertEqual(log.lines.suffix(2).map(\.text), ["Reconnecting", "Connected"])
    }

    func testHiddenScreenIsNotFollowed() async throws {
        let home = try await fixture.add("Home")
        await fixture.connectFully(home)
        XCTAssertFalse(log.isFollowing)
        XCTAssertEqual(log.lines, [])
        await log.refresh()
        XCTAssertEqual(log.lines.last?.text, "Connected")
        log.isVisible = true
        XCTAssertTrue(log.isFollowing)
        log.isVisible = false
        XCTAssertFalse(log.isFollowing)
    }

    func testEndedSessionThenNewSession() async throws {
        let home = try await fixture.add("Home")
        log.isVisible = true
        await fixture.connectFully(home)
        await waitUntil("live") { log.lines.last?.text == "Connected" }
        let firstStart = log.header?.sessionStart

        let disconnect = Task { await fixture.connection.disconnect() }
        await waitUntil("disconnecting") { fixture.connection.state == .disconnecting }
        fixture.backend.advance()
        await disconnect.value
        // The extension wrote its snapshot; the screen shows it.
        await waitUntil("snapshot shown") { log.source == .lastSession }
        XCTAssertEqual(log.lines.last?.text, "Disconnected")
        XCTAssertEqual(log.header?.sessionStart, firstStart)
        XCTAssertFalse(log.isFollowing)

        fixture.clock.advance(by: 120)
        await fixture.connectFully(home)
        await waitUntil("new session") { log.source == .live && log.lines.last?.text == "Connected" }
        XCTAssertEqual(log.lines.count, 7)
        XCTAssertEqual(log.lines.first?.id, 1)
        XCTAssertNotEqual(log.header?.sessionStart, firstStart)
    }
}

/// The stand-in answers like the real extension.
@MainActor
final class StandInTests: XCTestCase {
    func testMessages() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let home = try await fixture.add("Home")
        let handle = fixture.handle(home)
        let backend = fixture.backend
        let none = await backend.sendMessage(TunnelRequest.status.encoded(), to: handle)
        XCTAssertNil(none)

        try await backend.start(handle, signIn: nil)
        let garbled = await backend.sendMessage(Data([1, 2, 3]), to: handle)
        XCTAssertNil(garbled)
        let newer = try VersionedCoding.encode(["kind": "status"], version: tunnelMessageVersion + 1)
        let unsupported = await backend.sendMessage(newer, to: handle)
        XCTAssertEqual(unsupported.flatMap(TunnelReply.decode), .unsupported(supportedVersion: tunnelMessageVersion))

        let reply = await backend.sendMessage(TunnelRequest.status.encoded(), to: handle)
        guard case .status(let status)? = reply.flatMap(TunnelReply.decode) else { return XCTFail("no status") }
        XCTAssertEqual(status.phase, .starting)
        XCTAssertEqual(status.step, .preparing)
        XCTAssertEqual(status.serverHost, "vpn.example.net")
        XCTAssertNil(status.tunnelAddressIPv4)

        let page = await backend.sendMessage(TunnelRequest.log(after: 0).encoded(), to: handle)
        guard case .log(let log)? = page.flatMap(TunnelReply.decode) else { return XCTFail("no log") }
        XCTAssertEqual(log.entries.map(\.text), ["Connecting to vpn.example.net:1194 (UDP)"])
        XCTAssertEqual(log.nextAfter, 1)
        XCTAssertFalse(log.hasMore)
    }

    func testAutomaticTimingReachesConnected() async throws {
        let fixture = Fixture(timing: .automatic(step: .milliseconds(1), stop: .milliseconds(1)))
        defer { fixture.tearDown() }
        let home = try await fixture.add("Home")
        let handle = fixture.handle(home)
        try await fixture.backend.start(handle, signIn: nil)
        await waitUntil("connected") { fixture.backend.status(of: handle) == .connected }
        fixture.backend.stop(handle)
        await waitUntil("disconnected") { fixture.backend.status(of: handle) == .disconnected }
        let lastError = await fixture.backend.lastDisconnectError(for: handle)
        XCTAssertNil(lastError)
    }

    /// The automatic reconnect: once per session, the Since row starts anew afterwards.
    func testAutomaticReconnect() async throws {
        let fixture = Fixture(timing: .automatic(step: .milliseconds(1), stop: .milliseconds(1)))
        defer { fixture.tearDown() }
        fixture.backend.automaticReconnect = .init(after: .milliseconds(30), duration: .milliseconds(300))
        let home = try await fixture.add("Home")
        let connection = fixture.connection
        connection.isVisible = true
        await connection.connect(home.id)
        await waitUntil("connected") { connection.state == .connected && connection.details?.connectedSince != nil }
        let since = try XCTUnwrap(connection.details?.connectedSince)

        await waitUntil("reconnecting") { connection.state == .reconnecting }
        fixture.clock.advance(by: 5)
        XCTAssertEqual(connection.primaryAction, .disconnect)
        await waitUntil("the step is seen") { connection.tunnelStatus?.step == .reconnecting }
        XCTAssertEqual(connection.details?.connectedSince, since)

        await waitUntil("connected again", timeout: .seconds(5)) { connection.state == .connected }
        await waitUntil("the new start is seen") { connection.details?.connectedSince == fixture.clock.now }
        XCTAssertGreaterThan(fixture.clock.now, since)
        // Only once.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(connection.state, .connected)
        let lines = await logTexts(fixture, home)
        XCTAssertEqual(lines.filter { $0 == "Reconnecting" }.count, 1)
    }

    /// Extra lines fill the log once, after the first Connected, across more than one page.
    func testExtraLogLines() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let log = fixture.log
        fixture.backend.extraLogLines = 230
        let home = try await fixture.add("Home")
        log.isVisible = true
        await fixture.connectFully(home)
        await waitUntil("all pages read") { log.lines.count == 7 + 230 }
        XCTAssertEqual(log.lines.first?.text, "Connecting to vpn.example.net:1194 (UDP)")
        XCTAssertEqual(log.lines[6].text, "Connected")
        XCTAssertEqual(log.lines[7].text, "Test line 1 of 230")
        XCTAssertEqual(log.lines.last?.text, "Test line 230 of 230")
        XCTAssertGreaterThan(log.lines.count + 6, LogPage.maximumEntries)

        fixture.backend.reconnect(fixture.handle(home))
        fixture.backend.advance()
        await waitUntil("reconnected") { log.lines.last?.text == "Connected" }
        XCTAssertEqual(log.lines.count, 7 + 230 + 2)
    }

    /// The readable lines of the session of `profile`, read from the stand-in.
    private func logTexts(_ fixture: Fixture, _ profile: Profile) async -> [String] {
        var texts: [String] = []
        var after: UInt64 = 0
        while true {
            guard let data = await fixture.backend.sendMessage(TunnelRequest.log(after: after).encoded(),
                                                                to: fixture.handle(profile)),
                  case .log(let page)? = TunnelReply.decode(data) else { return texts }
            texts += page.entries.filter { $0.kind == .event }.map(\.text)
            after = page.nextAfter
            if !page.hasMore { return texts }
        }
    }

    func testConfigurationsPersist() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let home = try await fixture.add("Home")
        try await fixture.backend.setOnDemand(false, for: fixture.handle(home))
        let again = StandInVPNBackend(defaults: fixture.defaults, snapshotURL: nil, timing: .manual)
        let configurations = try await again.loadConfigurations()
        XCTAssertEqual(configurations.map(\.profile), [home])
        XCTAssertEqual(configurations.first?.status, .disconnected)
    }
}
