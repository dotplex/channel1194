// Sign-in with the real profile evaluation and the real client, without a server: the
// private key is read before any network use, and the profiles' remote is a closed port
// on the loopback address. A session that gets past the key is refused there, retries and
// ends with the engine's first-connect timeout.

import Bridge
import Foundation
import TestMaterial
import XCTest

@testable import Shared
@testable import TunnelCore

final class SignInClientTests: XCTestCase {
    private static let firstConnectTimeout: TimeInterval = 3

    private struct Outcome {
        var failure: TunnelFailure?
        var entries: [LogEntry]

        var reason: TunnelFailure.Reason? { failure?.reason }
        /// The client got past reading the profile and key and tried to reach the server.
        var contactedServer: Bool { entries.contains { $0.kind == .event && $0.text == "Contacting the server" } }
        var text: String { entries.map(\.text).joined(separator: "\n") }
    }

    /// Runs the real engine with the real client and evaluation on `text` and waits for the
    /// start to complete.
    private func run(_ text: String, signIn: SessionSignIn?) throws -> Outcome {
        let profile = Profile(name: "Fixture", serverHost: "127.0.0.1", serverPort: 9, transportProtocol: "TCP")
        let store = InMemorySecretStore()
        try store.setData(Data(text.utf8), for: profile.secretKey)
        let host = FakeHost()
        let engine = TunnelEngine(host: host, pathObserver: nil, clientFactory: BridgeSessionClient.factory,
                                  profileChecker: BridgeProfileChecker.check, stopGracePeriod: 5,
                                  firstConnectTimeout: Self.firstConnectTimeout)
        let started = expectation(description: "started")
        let result = Locked<(any Error)?>(nil)
        engine.start(providerConfiguration: profile.providerConfiguration, secretStore: store, signIn: signIn,
                     guiVersion: "SignInClientTests 1.0", logSnapshotURL: nil) { error in
            result.value = error
            started.fulfill()
        }
        wait(for: [started], timeout: Self.firstConnectTimeout + 15)
        XCTAssertTrue(host.applied.value.isEmpty, "no tunnel was set up")
        return Outcome(failure: result.value.flatMap { TunnelFailure(error: $0) }, entries: engine.logEntries)
    }

    // MARK: Private key password

    func testWrongKeyPasswordIsRejected() throws {
        for (name, key) in [("PKCS #8", TestKeyMaterial.encryptedPKCS8Key),
                            ("traditional", TestKeyMaterial.encryptedTraditionalKey)] {
            let wrong = TestKeyMaterial.keyPassword + "-wrong"
            let outcome = try run(TestKeyMaterial.profile(key: key), signIn: SessionSignIn(privateKeyPassword: wrong))
            XCTAssertEqual(outcome.reason, .privateKeyPasswordRejected, name)
            XCTAssertFalse(outcome.contactedServer, "\(name): the session ends at the key")
            XCTAssertTrue(outcome.entries.contains { $0.kind == .event && $0.text == "The private key password was not accepted" },
                          name)
            XCTAssertFalse(outcome.text.contains(wrong), "\(name): the password stays out of the log")
        }
    }

    func testRightKeyPasswordGetsPastTheKey() throws {
        for (name, key) in [("PKCS #8", TestKeyMaterial.encryptedPKCS8Key),
                            ("traditional", TestKeyMaterial.encryptedTraditionalKey)] {
            let outcome = try run(TestKeyMaterial.profile(key: key),
                                  signIn: SessionSignIn(privateKeyPassword: TestKeyMaterial.keyPassword))
            XCTAssertEqual(outcome.reason, .serverTimeout, "\(name): ends at the closed port, not at the key")
            XCTAssertTrue(outcome.contactedServer, name)
            XCTAssertFalse(outcome.text.contains(TestKeyMaterial.keyPassword), "\(name): the password stays out of the log")
        }
    }

    func testStoredKeyPasswordIsUsed() throws {
        let profile = Profile(name: "Fixture", serverHost: "127.0.0.1", serverPort: 9, transportProtocol: "TCP")
        let store = InMemorySecretStore()
        try store.setData(Data(TestKeyMaterial.profile(key: TestKeyMaterial.encryptedPKCS8Key).utf8), for: profile.secretKey)
        try store.setData(StoredCredentials(privateKeyPassword: TestKeyMaterial.keyPassword).encoded(), for: profile.credentialsKey)
        let engine = TunnelEngine(host: FakeHost(), pathObserver: nil, clientFactory: BridgeSessionClient.factory,
                                  profileChecker: BridgeProfileChecker.check, stopGracePeriod: 5,
                                  firstConnectTimeout: Self.firstConnectTimeout)
        let started = expectation(description: "started")
        let result = Locked<(any Error)?>(nil)
        engine.start(providerConfiguration: profile.providerConfiguration, secretStore: store, signIn: nil,
                     guiVersion: nil, logSnapshotURL: nil) { error in
            result.value = error
            started.fulfill()
        }
        wait(for: [started], timeout: Self.firstConnectTimeout + 15)
        XCTAssertEqual(result.value.flatMap { TunnelFailure(error: $0) }?.reason, .serverTimeout)
    }

    func testMissingKeyPasswordEndsBeforeTheClient() throws {
        let outcome = try run(TestKeyMaterial.profile(key: TestKeyMaterial.encryptedPKCS8Key), signIn: nil)
        XCTAssertEqual(outcome.failure, TunnelFailure(.credentialsRequired, detail: "missing private key password"))
        XCTAssertFalse(outcome.contactedServer)
    }

    func testUnencryptedKeyNeedsNoPassword() throws {
        let outcome = try run(TestKeyMaterial.profile(key: TestKeyMaterial.plainKey), signIn: nil)
        XCTAssertEqual(outcome.reason, .serverTimeout)
        XCTAssertTrue(outcome.contactedServer)
    }

    // MARK: askpass

    /// Receives what a bare client reports, to see the core's own answer to a profile.
    private final class EndRecorder: SessionClientDelegate {
        let ended = DispatchSemaphore(value: 0)
        var end: SessionEnd?

        func sessionClient(didReceive event: CoreEvent) {}
        func sessionClient(establishWith configuration: TunnelNetworkConfiguration,
                           completion: @escaping @Sendable (Bool) -> Void) { completion(false) }
        func sessionClient(didReceivePackets packets: [Data], protocols: [NSNumber]) {}
        func sessionClient(didLog message: String) {}
        func sessionClient(didTearDownDisconnecting disconnecting: Bool) {}
        func sessionClient(didFinishWith end: SessionEnd) {
            self.end = end
            ended.signal()
        }
    }

    func testCoreRefusesAskpassAtConnect() {
        // The finding behind the engine's handling: the core's evaluation accepts the
        // profile, its connect ends on the unused option.
        let text = TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: "askpass\n")
        XCTAssertFalse(ProfileEvaluation.evaluate(profile: text).isError)
        let queue = DispatchQueue(label: "askpass.client")
        let recorder = EndRecorder()
        let client = BridgeSessionClient.factory(TunnelConfiguration(profile: text), recorder, queue)
        client.connect()
        if recorder.ended.wait(timeout: .now() + 10) == .timedOut {
            client.stop()
            _ = recorder.ended.wait(timeout: .now() + 10)
        }
        let end = queue.sync { recorder.end }
        XCTAssertEqual(end?.isError, true)
        XCTAssertEqual(end?.label, "UNUSED_OPTIONS_ERROR")
        XCTAssertTrue(end?.message.contains("askpass") ?? false)
    }

    func testProfileWithAskpassConnects() throws {
        for extra in ["askpass\n", "askpass key-password.txt\n", "askpass \"key password.txt\" # comment\n"] {
            let plain = try run(TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: extra), signIn: nil)
            XCTAssertEqual(plain.reason, .serverTimeout, "plain key, \(extra)")
            XCTAssertTrue(plain.contactedServer, "plain key, \(extra)")
        }
        let encrypted = try run(TestKeyMaterial.profile(key: TestKeyMaterial.encryptedPKCS8Key, extra: "askpass\n"),
                                signIn: SessionSignIn(privateKeyPassword: TestKeyMaterial.keyPassword))
        XCTAssertEqual(encrypted.reason, .serverTimeout)
        XCTAssertTrue(encrypted.contactedServer)
        XCTAssertTrue(encrypted.entries.contains {
            $0.kind == .detail && $0.text == "Profile lines that do not apply here are ignored: askpass"
        })
    }

    // MARK: Directives the core does not use

    func testProfileWithIgnoredDirectivesConnects() throws {
        let outcome = try run(TestKeyMaterial.profile(key: TestKeyMaterial.plainKey,
                                                      extra: "status vpn.status 10\nlog vpn.log\naskpass\nstatus other\n"),
                              signIn: nil)
        XCTAssertEqual(outcome.reason, .serverTimeout)
        XCTAssertTrue(outcome.contactedServer)
        XCTAssertTrue(outcome.entries.contains {
            $0.kind == .detail && $0.text == "Profile lines that do not apply here are ignored: status, log, askpass"
        }, outcome.text)
    }

    func testStoredProfileWithUnusableDirectivesDoesNotStart() throws {
        let outcome = try run(TestKeyMaterial.profile(key: TestKeyMaterial.plainKey,
                                                      extra: "log vpn.log\ntopology subnet\nverify-hash AB:CD:EF\n"),
                              signIn: nil)
        XCTAssertEqual(outcome.failure, TunnelFailure(.profileInvalid, detail: "lines the core refuses: topology, verify-hash"))
        XCTAssertFalse(outcome.contactedServer)
        XCTAssertTrue(outcome.entries.contains {
            $0.kind == .detail && $0.text == "Cannot start: lines the core refuses: topology, verify-hash"
        }, outcome.text)
        XCTAssertFalse(outcome.text.contains("AB:CD"), "names only")
    }
}
