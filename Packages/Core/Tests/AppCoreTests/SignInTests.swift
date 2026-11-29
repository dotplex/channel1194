import Foundation
import XCTest

@testable import AppCore
@testable import Shared

/// The kinds of profile the sign-in tests use.
private enum Kind {
    static let userPass = SignInRequirements(clientCertificate: true, userNameAndPassword: true)
    static let noSave = SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                           allowsPasswordSave: false)
    static let fixedName = SignInRequirements(userNameAndPassword: true, lockedUserName: "fixed")
    static let challenge = SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                              staticChallenge: StaticChallenge(text: "Code", echo: true))
    static let keyPassword = SignInRequirements(clientCertificate: true, privateKeyPassword: true)
    static let both = SignInRequirements(clientCertificate: true, userNameAndPassword: true, privateKeyPassword: true)
}

@MainActor
final class ConnectionModelSignInTests: XCTestCase {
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

    private func use(_ profile: Profile) -> StandInVPNBackend.SignInUse? {
        backend.lastSignInUse(of: fixture.handle(profile))
    }

    private func values(_ profile: Profile) -> SessionSignIn? {
        backend.lastSignInValuesForTesting(of: fixture.handle(profile))
    }

    /// Walks a started session of a manual stand-in to its end: connected, or a failure.
    private func walk(_ profile: Profile, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("started", file: file, line: line) {
            store.status(of: profile.id).isActive || connection.failure != nil
        }
        for _ in 0..<4 where store.status(of: profile.id) == .connecting { backend.advance() }
        await waitUntil("connected or failed", file: file, line: line) {
            connection.state == .connected || connection.failure != nil
        }
    }

    private func disconnect(file: StaticString = #filePath, line: UInt = #line) async {
        let task = Task { await connection.disconnect() }
        await waitUntil("disconnecting", file: file, line: line) { connection.state == .disconnecting }
        backend.advance()
        await task.value
        await waitUntil("not connected", file: file, line: line) { connection.state == .notConnected }
    }

    // MARK: - Whether Connect asks, and what the prompt holds

    func testCertificateOnly() async throws {
        let home = try await fixture.add("Home")
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        XCTAssertNil(connection.signInDetailsPrompt(for: home.id))
        // Nothing to ask: the entry connects as Connect does.
        let started = await connection.connect(home.id, entry: SignInEntry())
        XCTAssertTrue(started)
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse())
    }

    func testPasswordSaved() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        XCTAssertNil(connection.signInPrompt())
        let prompt = try XCTUnwrap(connection.signInDetailsPrompt(for: home.id))
        XCTAssertEqual(prompt, SignInPrompt(profileID: home.id, profileName: "Home", userName: .editable(initial: "jane"),
                                            password: .init(isSaved: true), staticChallenge: nil,
                                            privateKeyPassword: nil, showsSavePassword: true,
                                            savePasswordInitially: true, reason: nil))
        XCTAssertEqual(prompt.initialEntry, SignInEntry(userName: "jane", savePassword: true))
        XCTAssertTrue(prompt.isComplete(prompt.initialEntry))

        await connection.connect(home.id)
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStore: [.userName, .password]))
    }

    func testPasswordNotSaved() async throws {
        // Nothing stored: the user name is asked too, and Save Password starts on.
        let fresh = try await fixture.add("Fresh", signIn: Kind.userPass)
        let first = try XCTUnwrap(connection.signInPrompt(forConnecting: fresh.id))
        XCTAssertEqual(first.userName, .editable(initial: nil))
        XCTAssertEqual(first.password, .init(isSaved: false))
        XCTAssertTrue(first.showsSavePassword)
        XCTAssertTrue(first.savePasswordInitially)
        XCTAssertEqual(first.missingFields(in: first.initialEntry), [.userName, .password])

        // A stored user name without a password: the user turned Save Password off before.
        let named = try await fixture.add("Named", signIn: Kind.userPass,
                                          credentials: StoredCredentials(userName: "jane"))
        let second = try XCTUnwrap(connection.signInPrompt(forConnecting: named.id))
        XCTAssertEqual(second.userName, .editable(initial: "jane"))
        XCTAssertFalse(second.savePasswordInitially)
        XCTAssertEqual(second.missingFields(in: second.initialEntry), [.password])
    }

    func testSavingNotAllowed() async throws {
        let home = try await fixture.add("Home", signIn: Kind.noSave, credentials: StoredCredentials(userName: "jane"))
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(prompt.password, .init(isSaved: false))
        XCTAssertFalse(prompt.showsSavePassword)
        XCTAssertFalse(prompt.savePasswordInitially)

        let started = await connection.connect(home.id, entry: SignInEntry(userName: "jane", password: "typed",
                                                                            savePassword: true))
        XCTAssertTrue(started)
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        // Used for the connect, not stored.
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStart: [.userName, .password]))
        XCTAssertEqual(values(home)?.password, "typed")
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "jane"))
        // So the next Connect asks again.
        XCTAssertNotNil(connection.signInPrompt(forConnecting: home.id))
    }

    func testFixedUserName() async throws {
        let saved = try await fixture.add("Saved", signIn: Kind.fixedName,
                                          credentials: StoredCredentials(password: "secret"))
        XCTAssertNil(connection.signInPrompt(forConnecting: saved.id))
        XCTAssertEqual(connection.signInDetailsPrompt(for: saved.id)?.userName, .fixed("fixed"))

        let unsaved = try await fixture.add("Unsaved", signIn: Kind.fixedName)
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: unsaved.id))
        XCTAssertEqual(prompt.userName, .fixed("fixed"))
        XCTAssertEqual(prompt.initialEntry.userName, nil)
        XCTAssertEqual(prompt.missingFields(in: prompt.initialEntry), [.password])
        // A user name typed anyway is neither sent nor stored.
        await connection.connect(unsaved.id, entry: SignInEntry(userName: "other", password: "typed", savePassword: false))
        await walk(unsaved)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(values(unsaved)?.userName, "fixed")
        XCTAssertEqual(use(unsaved), StandInVPNBackend.SignInUse(fromStart: [.password]))
        XCTAssertNil(try fixture.storedCredentials(unsaved))
    }

    func testStaticChallenge() async throws {
        let home = try await fixture.add("Home", signIn: Kind.challenge,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(prompt.staticChallenge, StaticChallenge(text: "Code", echo: true))
        XCTAssertEqual(prompt.password, .init(isSaved: true))
        XCTAssertEqual(prompt.missingFields(in: prompt.initialEntry), [.staticChallengeResponse])

        // The saved password with the typed code.
        var entry = prompt.initialEntry
        entry.staticChallengeResponse = "123456"
        await connection.connect(home.id, entry: entry)
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStart: [.userName, .staticChallengeResponse],
                                                              fromStore: [.password]))
        XCTAssertEqual(values(home)?.staticChallengeResponse, "123456")
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "jane", password: "secret"))

        // The code is asked again at the next connect; without it the session cannot start.
        XCTAssertNotNil(connection.signInPrompt(forConnecting: home.id))
        await disconnect()
        await connection.connect(home.id)
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure?.reason, .credentialsRequired)
        XCTAssertEqual(use(home)?.missing, [.staticChallengeResponse])
    }

    func testPrivateKeyPassword() async throws {
        let saved = try await fixture.add("Saved", signIn: Kind.keyPassword,
                                          credentials: StoredCredentials(privateKeyPassword: "key"))
        XCTAssertNil(connection.signInPrompt(forConnecting: saved.id))
        let details = try XCTUnwrap(connection.signInDetailsPrompt(for: saved.id))
        XCTAssertEqual(details.userName, SignInPrompt.UserNameField.none)
        XCTAssertNil(details.password)
        XCTAssertEqual(details.privateKeyPassword, .init(isSaved: true))
        XCTAssertTrue(details.showsSavePassword)

        let unsaved = try await fixture.add("Unsaved", signIn: Kind.keyPassword)
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: unsaved.id))
        XCTAssertEqual(prompt.privateKeyPassword, .init(isSaved: false))
        XCTAssertTrue(prompt.savePasswordInitially)
        XCTAssertEqual(prompt.missingFields(in: prompt.initialEntry), [.privateKeyPassword])
        await connection.connect(unsaved.id, entry: SignInEntry(privateKeyPassword: "key", savePassword: true))
        await walk(unsaved)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(try fixture.storedCredentials(unsaved), StoredCredentials(privateKeyPassword: "key"))
        XCTAssertNil(connection.signInPrompt(forConnecting: unsaved.id))
    }

    func testBothPasswords() async throws {
        let all = try await fixture.add("All", signIn: Kind.both,
                                        credentials: StoredCredentials(userName: "jane", password: "secret",
                                                                       privateKeyPassword: "key"))
        XCTAssertNil(connection.signInPrompt(forConnecting: all.id))

        let partly = try await fixture.add("Partly", signIn: Kind.both,
                                           credentials: StoredCredentials(userName: "jane", password: "secret"))
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: partly.id))
        XCTAssertEqual(prompt.password, .init(isSaved: true))
        XCTAssertEqual(prompt.privateKeyPassword, .init(isSaved: false))
        XCTAssertTrue(prompt.savePasswordInitially)
        XCTAssertEqual(prompt.missingFields(in: prompt.initialEntry), [.privateKeyPassword])
    }

    // MARK: - Storing the entry

    func testSaveOnStoresTheTypedValues() async throws {
        let home = try await fixture.add("Home", signIn: Kind.both)
        let entry = SignInEntry(userName: "jane", password: "secret", privateKeyPassword: "key", savePassword: true)
        await connection.connect(home.id, entry: entry)
        XCTAssertEqual(try fixture.storedCredentials(home),
                       StoredCredentials(userName: "jane", password: "secret", privateKeyPassword: "key"))
        XCTAssertEqual(store.userName(for: home.id), "jane")
        XCTAssertTrue(store.hasSavedSignInPassword(home.id))
        XCTAssertTrue(store.hasSavedPrivateKeyPassword(home.id))
        await walk(home)
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStart: [.userName, .password, .privateKeyPassword]))
    }

    func testSaveOffKeepsTheUserNameOnly() async throws {
        let home = try await fixture.add("Home", signIn: Kind.both,
                                         credentials: StoredCredentials(userName: "jane", password: "old",
                                                                        privateKeyPassword: "oldkey"))
        let entry = SignInEntry(userName: "joan", password: "new", privateKeyPassword: "newkey", savePassword: false)
        await connection.connect(home.id, entry: entry)
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "joan"))
        XCTAssertFalse(store.hasSavedPassword(home.id))
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(values(home), SessionSignIn(userName: "joan", password: "new", privateKeyPassword: "newkey"))
        // The switch starts off next time.
        XCTAssertEqual(connection.signInPrompt(forConnecting: home.id)?.savePasswordInitially, false)
    }

    func testEmptyFieldUsesTheSavedValue() async throws {
        let home = try await fixture.add("Home", signIn: Kind.both,
                                         credentials: StoredCredentials(userName: "jane", password: "secret",
                                                                        privateKeyPassword: "key"))
        let prompt = try XCTUnwrap(connection.signInDetailsPrompt(for: home.id))
        var entry = prompt.initialEntry
        entry.password = ""
        entry.privateKeyPassword = "newkey"
        XCTAssertTrue(prompt.isComplete(entry))
        await connection.connect(home.id, entry: entry)
        XCTAssertEqual(try fixture.storedCredentials(home),
                       StoredCredentials(userName: "jane", password: "secret", privateKeyPassword: "newkey"))
        await walk(home)
        // The empty field is not sent: the session reads the stored password.
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStart: [.userName, .privateKeyPassword],
                                                              fromStore: [.password]))
        XCTAssertEqual(values(home)?.password, "secret")
    }

    func testSaveOffWithAnEmptyFieldUsesTheSavedValueOnce() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        await connection.connect(home.id, entry: SignInEntry(userName: "jane", password: "", savePassword: false))
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "jane"))
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(use(home), StandInVPNBackend.SignInUse(fromStart: [.userName, .password]))
        XCTAssertEqual(values(home)?.password, "secret")
    }

    func testIncompleteEntryStartsNothing() async throws {
        let home = try await fixture.add("Home", signIn: Kind.challenge, credentials: StoredCredentials(userName: "jane"))
        let entry = SignInEntry(userName: "joan", password: "", staticChallengeResponse: "123456", savePassword: false)
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(prompt.missingFields(in: entry), [.password])
        let started = await connection.connect(home.id, entry: entry)
        XCTAssertFalse(started)
        XCTAssertEqual(connection.state, .notConnected)
        XCTAssertNil(connection.pendingProfileID)
        XCTAssertNil(use(home))
        // Nothing stored either.
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "jane"))
        // An editable user name cleared by the user counts as missing too.
        XCTAssertEqual(prompt.missingFields(in: SignInEntry(userName: "", password: "p", staticChallengeResponse: "1")),
                       [.userName])
    }

    func testEntryWhileConnectedIsStoredOnly() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        await fixture.connectFully(home)
        let started = await connection.connect(home.id, entry: SignInEntry(userName: "jane", password: "newer",
                                                                            savePassword: true))
        XCTAssertTrue(started)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(userName: "jane", password: "newer"))
        // The running session keeps what it started with.
        XCTAssertEqual(values(home)?.password, "secret")
    }

    // MARK: - After a refusal

    func testRejectedPasswordAsksAgain() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane",
                                                                        password: StandInVPNBackend.rejectedPassword))
        connection.isVisible = true
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        await connection.connect(home.id)
        await walk(home)
        XCTAssertEqual(connection.failure?.reason, .credentialsRejected)
        XCTAssertEqual(connection.state, .notConnected)

        // Everything is stored, yet Connect asks, and says why.
        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(prompt.reason, .credentialsRejected)
        XCTAssertEqual(prompt.password, .init(isSaved: true))
        XCTAssertEqual(connection.signInDetailsPrompt(for: home.id)?.reason, .credentialsRejected)

        // A new entry ends the memory at once.
        await connection.connect(home.id, entry: SignInEntry(userName: "jane", password: "right", savePassword: true))
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertNil(connection.failure)
    }

    func testRejectionIsForgottenAfterAConnect() async throws {
        let home = try await fixture.add("Home", signIn: Kind.challenge,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        await connection.connect(home.id, entry: SignInEntry(userName: "jane",
                                                             staticChallengeResponse: StandInVPNBackend.rejectedChallengeResponse))
        await walk(home)
        XCTAssertEqual(connection.failure?.reason, .credentialsRejected)
        XCTAssertEqual(connection.signInPrompt(forConnecting: home.id)?.reason, .credentialsRejected)

        // A session that connects, here one started elsewhere with the right values, ends it.
        try await backend.start(fixture.handle(home), signIn: SessionSignIn(staticChallengeResponse: "123456"))
        await waitUntil("the session is seen") { connection.failure == nil && store.status(of: home.id).isActive }
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id)?.reason)
    }

    func testRejectedPrivateKeyPasswordAsksAgain() async throws {
        let home = try await fixture.add("Home", signIn: Kind.keyPassword,
                                         credentials: StoredCredentials(
                                            privateKeyPassword: StandInVPNBackend.rejectedPrivateKeyPassword))
        await connection.connect(home.id)
        await walk(home)
        XCTAssertEqual(connection.failure?.reason, .privateKeyPasswordRejected)

        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(prompt.reason, .privateKeyPasswordRejected)
        // The stored one was the one refused: it must be typed again.
        XCTAssertEqual(prompt.privateKeyPassword, .init(isSaved: false))
        XCTAssertEqual(prompt.missingFields(in: prompt.initialEntry), [.privateKeyPassword])

        await connection.connect(home.id, entry: SignInEntry(privateKeyPassword: "right", savePassword: true))
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        XCTAssertEqual(try fixture.storedCredentials(home), StoredCredentials(privateKeyPassword: "right"))
    }

    func testCredentialsRequiredFromTheSessionAsks() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        // The stored item becomes unreadable behind the app's back.
        try fixture.secrets.setData(Data([1, 2, 3]), for: home.credentialsKey)
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
        await connection.connect(home.id)
        await waitUntil("the failure is known") { connection.failure != nil }
        XCTAssertEqual(connection.failure?.reason, .credentialsRequired)

        let prompt = try XCTUnwrap(connection.signInPrompt(forConnecting: home.id))
        XCTAssertNil(prompt.reason)
        // What the app thought was saved could not be used: it must be typed.
        XCTAssertEqual(prompt.password, .init(isSaved: false))
        await connection.connect(home.id, entry: SignInEntry(userName: "jane", password: "secret", savePassword: true))
        await walk(home)
        XCTAssertEqual(connection.state, .connected)
        XCTAssertNil(connection.signInPrompt(forConnecting: home.id))
    }

    func testEntryDescriptionHoldsNoValue() {
        let entry = SignInEntry(userName: "user-value", password: "password-value",
                                staticChallengeResponse: "response-value", privateKeyPassword: "key-value")
        var dumped = ""
        dump(entry, to: &dumped)
        for text in [entry.description, entry.debugDescription, String(describing: entry), String(reflecting: entry),
                     "\(entry)", dumped] {
            for value in ["user-value", "password-value", "response-value", "key-value"] {
                XCTAssertFalse(text.contains(value), text)
            }
        }
        XCTAssertEqual(entry.description, "SignInEntry(userName: set, password: set, staticChallengeResponse: set, "
                       + "privateKeyPassword: set, savePassword: true)")
    }
}

// MARK: - Stand-in

/// The stand-in signs in by the engine's rules.
@MainActor
final class StandInSignInTests: XCTestCase {
    private var fixture: Fixture!

    override func setUp() async throws {
        fixture = Fixture()
    }

    override func tearDown() async throws {
        fixture?.tearDown()
        fixture = nil
    }

    private var backend: StandInVPNBackend { fixture.backend }

    /// Starts `profile` with `signIn`, moves it on until it ends or connects, and returns
    /// the failure it ended with.
    private func run(_ profile: Profile, signIn: SessionSignIn?) async throws -> TunnelFailure? {
        let handle = fixture.handle(profile)
        try await backend.start(handle, signIn: signIn)
        for _ in 0..<4 where backend.status(of: handle) == .connecting { backend.advance() }
        let error = await backend.lastDisconnectError(for: handle)
        return error.flatMap { TunnelFailure(error: $0) }
    }

    private func logTexts(_ profile: Profile) async -> [String] {
        let page = await backend.sendMessage(TunnelRequest.log(after: 0).encoded(), to: fixture.handle(profile))
        guard case .log(let log)? = page.flatMap(TunnelReply.decode) else { return [] }
        return log.entries.map(\.text)
    }

    func testRejectedPassword() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass)
        let handle = fixture.handle(home)
        try await backend.start(handle, signIn: SessionSignIn(userName: "jane", password: StandInVPNBackend.rejectedPassword))
        for _ in 0..<3 { backend.advance() }
        // It reaches the authenticating step first.
        let reply = await backend.sendMessage(TunnelRequest.status.encoded(), to: handle)
        guard case .status(let status)? = reply.flatMap(TunnelReply.decode) else { return XCTFail("no status") }
        XCTAssertEqual(status.step, .authenticating)
        backend.advance()
        XCTAssertEqual(backend.status(of: handle), .disconnected)
        let error = await backend.lastDisconnectError(for: handle)
        XCTAssertEqual(error.flatMap { TunnelFailure(error: $0) }, TunnelFailure(.credentialsRejected, detail: "AUTH_FAILED"))
        let snapshot = try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL))
        XCTAssertTrue(snapshot.entries.map(\.text)
            .contains("User name, password or challenge answer rejected by the server"))
    }

    func testRejectedChallengeResponse() async throws {
        let home = try await fixture.add("Home", signIn: Kind.challenge,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        let failure = try await run(home, signIn: SessionSignIn(
            staticChallengeResponse: StandInVPNBackend.rejectedChallengeResponse))
        XCTAssertEqual(failure?.reason, .credentialsRejected)
        let other = try await run(home, signIn: SessionSignIn(staticChallengeResponse: "123456"))
        XCTAssertNil(other)
        XCTAssertEqual(backend.status(of: fixture.handle(home)), .connected)
    }

    func testRejectedPrivateKeyPassword() async throws {
        let home = try await fixture.add("Home", signIn: Kind.keyPassword)
        let handle = fixture.handle(home)
        try await backend.start(handle, signIn: SessionSignIn(
            privateKeyPassword: StandInVPNBackend.rejectedPrivateKeyPassword))
        XCTAssertEqual(backend.status(of: handle), .connecting)
        // It fails while preparing, on the first step.
        backend.advance()
        XCTAssertEqual(backend.status(of: handle), .disconnected)
        let error = await backend.lastDisconnectError(for: handle)
        XCTAssertEqual(error.flatMap { TunnelFailure(error: $0) }?.reason, .privateKeyPasswordRejected)
        let snapshot = try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL))
        XCTAssertTrue(snapshot.entries.map(\.text).contains("The private key password was not accepted"))
    }

    func testMissingValueEndsTheStartAtOnce() async throws {
        let home = try await fixture.add("Home", signIn: Kind.both, credentials: StoredCredentials(userName: "jane"))
        let handle = fixture.handle(home)
        let events = backend.events()
        try await backend.start(handle, signIn: nil)
        XCTAssertEqual(backend.status(of: handle), .disconnected)
        var seen: [VPNBackendEvent] = []
        for await event in events {
            seen.append(event)
            if seen.count == 3 { break }
        }
        XCTAssertEqual(seen, [.statusChanged(handle, .connecting), .statusChanged(handle, .disconnecting),
                              .statusChanged(handle, .disconnected)])
        let error = await backend.lastDisconnectError(for: handle)
        XCTAssertEqual(error.flatMap { TunnelFailure(error: $0) },
                       TunnelFailure(.credentialsRequired, detail: "missing password, private key password"))
        XCTAssertEqual(backend.lastSignInUse(of: handle),
                       StandInVPNBackend.SignInUse(fromStore: [.userName], missing: [.password, .privateKeyPassword]))
        let snapshot = try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL))
        XCTAssertEqual(snapshot.entries.filter { $0.kind == .event }.map(\.text),
                       ["Sign-in values missing", "Cannot start", "Disconnected"])
    }

    func testEmptyValueCountsAsMissing() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass)
        let failure = try await run(home, signIn: SessionSignIn(userName: "jane", password: ""))
        XCTAssertEqual(failure?.reason, .credentialsRequired)
        XCTAssertEqual(backend.lastSignInUse(of: fixture.handle(home))?.missing, [.password])
    }

    func testStartValuesComeBeforeStoredOnes() async throws {
        let home = try await fixture.add("Home", signIn: Kind.both,
                                         credentials: StoredCredentials(userName: "stored-name", password: "stored-pass",
                                                                        privateKeyPassword: "stored-key"))
        let handle = fixture.handle(home)
        let failure = try await run(home, signIn: SessionSignIn(password: "given-pass"))
        XCTAssertNil(failure)
        XCTAssertEqual(backend.lastSignInUse(of: handle),
                       StandInVPNBackend.SignInUse(fromStart: [.password], fromStore: [.userName, .privateKeyPassword]))
        XCTAssertEqual(backend.lastSignInValuesForTesting(of: handle),
                       SessionSignIn(userName: "stored-name", password: "given-pass", privateKeyPassword: "stored-key"))
    }

    func testChallengeResponseNeverFromTheStore() async throws {
        let home = try await fixture.add("Home", signIn: Kind.challenge,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        let failure = try await run(home, signIn: nil)
        XCTAssertEqual(failure?.reason, .credentialsRequired)
        XCTAssertEqual(backend.lastSignInUse(of: fixture.handle(home)),
                       StandInVPNBackend.SignInUse(fromStore: [.userName, .password], missing: [.staticChallengeResponse]))
    }

    func testOnDemandStartCarriesNoValues() async throws {
        let home = try await fixture.add("Home", signIn: Kind.userPass,
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        try await backend.setOnDemand(true, for: fixture.handle(home))
        XCTAssertEqual(backend.lastSignInUse(of: fixture.handle(home)),
                       StandInVPNBackend.SignInUse(fromStore: [.userName, .password]))
    }

    func testNoValueInAnyLogLineOrSnapshot() async throws {
        let values = ["name-1a2b", "pass-1a2b", "code-1a2b", "key-1a2b"]
        func check(_ texts: [String], file: StaticString = #filePath, line: UInt = #line) {
            for text in texts {
                for value in values + [StandInVPNBackend.rejectedPassword, StandInVPNBackend.rejectedChallengeResponse] {
                    XCTAssertFalse(text.contains(value), text, file: file, line: line)
                }
            }
        }
        var signIn = Kind.both
        signIn.staticChallenge = StaticChallenge(text: "Code", echo: false)
        let home = try await fixture.add("Home", signIn: signIn,
                                         credentials: StoredCredentials(userName: values[0], password: values[1]))
        let handle = fixture.handle(home)

        // Connected, with values from the start and the store.
        try await backend.start(handle, signIn: SessionSignIn(staticChallengeResponse: values[2],
                                                              privateKeyPassword: values[3]))
        for _ in 0..<4 { backend.advance() }
        XCTAssertEqual(backend.status(of: handle), .connected)
        check(await logTexts(home))
        backend.stop(handle)
        backend.advance()
        check(try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL)).entries.map(\.text))

        // Each refusal, and a missing value.
        for given in [SessionSignIn(password: StandInVPNBackend.rejectedPassword, staticChallengeResponse: values[2],
                                    privateKeyPassword: values[3]),
                      SessionSignIn(staticChallengeResponse: StandInVPNBackend.rejectedChallengeResponse,
                                    privateKeyPassword: values[3]),
                      SessionSignIn(staticChallengeResponse: values[2], privateKeyPassword: "wrong"),
                      SessionSignIn(privateKeyPassword: values[3])] {
            let failure = try await run(home, signIn: given)
            XCTAssertNotNil(failure)
            check([failure?.detail ?? ""])
            check(try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL)).entries.map(\.text))
        }
        XCTAssertFalse("\(String(describing: backend.lastSignInUse(of: handle)))".contains(values[0]))
    }
}

// MARK: - Rows

@MainActor
final class SignInSummaryTests: XCTestCase {
    func testRequirementsAndStoredValues() {
        let certificate = SignInSummary(requirements: .certificate, storedUserName: nil, hasSavedSignInPassword: false,
                                        hasSavedPrivateKeyPassword: false)
        XCTAssertTrue(certificate.usesCertificate)
        XCTAssertFalse(certificate.asksForUserNameAndPassword)
        XCTAssertNil(certificate.userName)
        XCTAssertEqual(certificate.password, .notAsked)
        XCTAssertFalse(certificate.asksForCodeAtEachConnect)
        XCTAssertFalse(certificate.credentialsInProfile)

        let saved = SignInSummary(requirements: Kind.userPass, storedUserName: "jane", hasSavedSignInPassword: true,
                                  hasSavedPrivateKeyPassword: false)
        XCTAssertTrue(saved.asksForUserNameAndPassword)
        XCTAssertEqual(saved.userName, "jane")
        XCTAssertFalse(saved.isUserNameFixed)
        XCTAssertEqual(saved.password, .saved)

        let notEntered = SignInSummary(requirements: Kind.userPass, storedUserName: nil, hasSavedSignInPassword: false,
                                       hasSavedPrivateKeyPassword: false)
        XCTAssertNil(notEntered.userName)
        XCTAssertEqual(notEntered.password, .notEntered)

        let noSave = SignInSummary(requirements: Kind.noSave, storedUserName: "jane", hasSavedSignInPassword: false,
                                   hasSavedPrivateKeyPassword: false)
        XCTAssertEqual(noSave.password, .askedAtEachConnect)

        let fixed = SignInSummary(requirements: Kind.fixedName, storedUserName: "stored", hasSavedSignInPassword: true,
                                  hasSavedPrivateKeyPassword: false)
        XCTAssertEqual(fixed.userName, "fixed")
        XCTAssertTrue(fixed.isUserNameFixed)
        XCTAssertFalse(fixed.usesCertificate)

        let challenge = SignInSummary(requirements: Kind.challenge, storedUserName: "jane", hasSavedSignInPassword: true,
                                      hasSavedPrivateKeyPassword: false)
        XCTAssertTrue(challenge.asksForCodeAtEachConnect)
        XCTAssertEqual(challenge.password, .saved)

        let partly = SignInSummary(requirements: Kind.both, storedUserName: "jane", hasSavedSignInPassword: true,
                                   hasSavedPrivateKeyPassword: false)
        XCTAssertTrue(partly.asksForPrivateKeyPassword)
        XCTAssertEqual(partly.password, .notEntered)

        let embedded = SignInSummary(requirements: SignInRequirements(clientCertificate: true, embeddedCredentials: true),
                                     storedUserName: nil, hasSavedSignInPassword: false, hasSavedPrivateKeyPassword: false)
        XCTAssertTrue(embedded.credentialsInProfile)
        XCTAssertEqual(embedded.password, .notAsked)
    }

    func testStoredProfileAndCandidate() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let home = try await fixture.add("Home", signIn: Kind.both,
                                         credentials: StoredCredentials(userName: "jane", password: "secret",
                                                                        privateKeyPassword: "key"))
        let summary = SignInSummary(profile: home, store: fixture.store)
        XCTAssertEqual(summary.userName, "jane")
        XCTAssertEqual(summary.password, .saved)
        try fixture.store.setCredentials(StoredCredentials(userName: "jane", password: "secret"), for: home.id)
        XCTAssertEqual(SignInSummary(profile: home, store: fixture.store).password, .notEntered)

        // A candidate's credentials count as the rule for saving keeps them.
        let candidate = ProfileCandidate(name: "New", serverHost: "vpn.example.net", serverPort: 1194,
                                         transportProtocol: "UDP", signIn: Kind.noSave, text: "client\n",
                                         credentials: StoredCredentials(userName: "jane", password: "secret"))
        let fromPage = SignInSummary(candidate: candidate)
        XCTAssertEqual(fromPage.userName, "jane")
        XCTAssertEqual(fromPage.password, .askedAtEachConnect)
        var savable = candidate
        savable.signIn = Kind.userPass
        XCTAssertEqual(SignInSummary(candidate: savable).password, .saved)
        savable.credentials = nil
        XCTAssertEqual(SignInSummary(candidate: savable).password, .notEntered)
    }
}
