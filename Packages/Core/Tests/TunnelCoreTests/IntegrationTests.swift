// Opt-in: runs the real engine and the real client against a server, with a fake host.
//
//   CORE_TEST_PROFILE=/path/to/profile.ovpn swift test --filter IntegrationTests
//
// Skipped when CORE_TEST_PROFILE is not set. Further variables, all optional:
//
//   CORE_TEST_AUTH_FILE          a file with the user name on line 1, the password on line 2
//                                and, for a profile with a static challenge, the answer on
//                                line 3.
//   CORE_TEST_KEY_PASSWORD_FILE  a file whose first line is the private key's password.
//   CORE_TEST_SIGN_IN_VIA        `options` (the default): every value comes with the start,
//                                as the start's SessionSignIn. `store`: user name, password
//                                and key password are StoredCredentials in the secret store,
//                                as the app saves them; the challenge answer still comes with
//                                the start.
//   CORE_TEST_WRONG              `password`, `challenge` or `keypassword` appends text to that
//                                value before use; `missing` gives the engine no values at all.
//                                The start must then fail with exactly credentialsRejected
//                                (password, challenge), privateKeyPasswordRejected
//                                (keypassword) or credentialsRequired (missing), without a
//                                tunnel. Without it the test expects a connection.
//   CORE_TEST_EXPECT_FAILURE     the name of a failure reason, such as
//                                `unsupportedServerConfiguration` for a server that shares
//                                no data-channel cipher with the client: the start must fail
//                                with exactly that reason, without a tunnel. Not together
//                                with CORE_TEST_WRONG.
//
// The test prints nothing of the profile, the server or the files: assertions only report
// counts, flags and failure reasons. In every run it also checks that no log entry and no
// line of the written log snapshot contains the password, the challenge answer or the key
// password.

import Foundation
import NetworkExtension
import XCTest

@testable import Shared
@testable import TunnelCore

final class IntegrationTests: XCTestCase {
    /// The values read from the files named by the environment.
    private struct SignInValues {
        var userName: String?
        var password: String?
        var challengeResponse: String?
        var keyPassword: String?
    }

    private enum Wrong: String {
        case password, challenge, keypassword, missing

        var expectedReason: TunnelFailure.Reason {
            switch self {
            case .password, .challenge: .credentialsRejected
            case .keypassword: .privateKeyPasswordRejected
            case .missing: .credentialsRequired
            }
        }
    }

    /// The lines of a file, without line ends; nil when it cannot be read.
    private func lines(ofFile path: String) -> [String]? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : String($0)
        }
    }

    private func nonEmpty(_ lines: [String], _ index: Int) -> String? {
        index < lines.count && !lines[index].isEmpty ? lines[index] : nil
    }

    func testConnectsToServer() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CORE_TEST_PROFILE"], !path.isEmpty else {
            throw XCTSkip("set CORE_TEST_PROFILE to the path of a profile to run this test")
        }
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            return XCTFail("cannot read the profile named by CORE_TEST_PROFILE")
        }

        var values = SignInValues()
        if let authPath = environment["CORE_TEST_AUTH_FILE"], !authPath.isEmpty {
            guard let lines = lines(ofFile: authPath) else { return XCTFail("cannot read CORE_TEST_AUTH_FILE") }
            values.userName = nonEmpty(lines, 0)
            values.password = nonEmpty(lines, 1)
            values.challengeResponse = nonEmpty(lines, 2)
        }
        if let keyPath = environment["CORE_TEST_KEY_PASSWORD_FILE"], !keyPath.isEmpty {
            guard let lines = lines(ofFile: keyPath) else { return XCTFail("cannot read CORE_TEST_KEY_PASSWORD_FILE") }
            values.keyPassword = nonEmpty(lines, 0)
        }
        // The values as given, for the check of the log; the changed ones are added below.
        var secrets = [values.password, values.challengeResponse, values.keyPassword].compactMap { $0 }

        let via = environment["CORE_TEST_SIGN_IN_VIA"].flatMap { $0.isEmpty ? nil : $0 } ?? "options"
        guard via == "options" || via == "store" else {
            return XCTFail("CORE_TEST_SIGN_IN_VIA must be options or store")
        }
        var wrong: Wrong?
        if let name = environment["CORE_TEST_WRONG"], !name.isEmpty {
            guard let value = Wrong(rawValue: name) else {
                return XCTFail("CORE_TEST_WRONG must be password, challenge, keypassword or missing")
            }
            wrong = value
        }
        // A failure expected for another reason than a wrong value, such as a server that
        // shares no data-channel cipher with the client.
        var expectedFailure = wrong?.expectedReason
        if let name = environment["CORE_TEST_EXPECT_FAILURE"], !name.isEmpty {
            guard wrong == nil,
                  let reason = TunnelFailure.Reason.allCases.first(where: { String(describing: $0) == name }) else {
                return XCTFail("CORE_TEST_EXPECT_FAILURE must name a failure reason and excludes CORE_TEST_WRONG")
            }
            expectedFailure = reason
        }
        switch wrong {
        case .password:
            guard let value = values.password else { return XCTFail("CORE_TEST_WRONG=password needs a password on line 2") }
            values.password = value + "-wrong"
        case .challenge:
            guard let value = values.challengeResponse else {
                return XCTFail("CORE_TEST_WRONG=challenge needs an answer on line 3")
            }
            values.challengeResponse = value + "-wrong"
        case .keypassword:
            guard let value = values.keyPassword else {
                return XCTFail("CORE_TEST_WRONG=keypassword needs CORE_TEST_KEY_PASSWORD_FILE")
            }
            values.keyPassword = value + "-wrong"
        case .missing:
            values = SignInValues()
        case nil:
            break
        }
        secrets += [values.password, values.challengeResponse, values.keyPassword].compactMap { $0 }
        secrets = secrets.filter { !$0.isEmpty }

        // The profile's server stays out of the log line and the status: placeholders only.
        let profile = Profile(name: "Integration", serverHost: "server", serverPort: 0, transportProtocol: "-")
        let store = InMemorySecretStore()
        try store.setData(Data(text.utf8), for: profile.secretKey)
        var signIn: SessionSignIn?
        if via == "store" {
            let stored = StoredCredentials(userName: values.userName, password: values.password,
                                           privateKeyPassword: values.keyPassword)
            if !stored.isEmpty { try store.setData(stored.encoded(), for: profile.credentialsKey) }
            if values.challengeResponse != nil { signIn = SessionSignIn(staticChallengeResponse: values.challengeResponse) }
        } else if values.userName != nil || values.password != nil || values.challengeResponse != nil
                    || values.keyPassword != nil {
            signIn = SessionSignIn(userName: values.userName, password: values.password,
                                   staticChallengeResponse: values.challengeResponse, privateKeyPassword: values.keyPassword)
        }
        let snapshotURL = FileManager.default.temporaryDirectory.appendingPathComponent("integration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: snapshotURL) }

        let host = FakeHost()
        let engine = TunnelEngine(host: host, pathObserver: FakePathObserver())

        let started = expectation(description: "started")
        let startError = Locked<(any Error)?>(nil)
        engine.start(providerConfiguration: profile.providerConfiguration, secretStore: store, signIn: signIn,
                     guiVersion: "IntegrationTests 1.0", logSnapshotURL: snapshotURL) { error in
            startError.value = error
            started.fulfill()
        }
        wait(for: [started], timeout: TunnelEngine.firstConnectTimeout + TunnelEngine.stopGracePeriod + 10)
        let failure = startError.value.map { TunnelFailure(error: $0)?.reason ?? .other }

        if let expectedFailure {
            XCTAssertEqual(failure, expectedFailure, "start fails with the expected reason")
            XCTAssertTrue(host.applied.value.compactMap { $0 }.isEmpty, "no tunnel was established")
        } else {
            XCTAssertNil(failure, "start failed")
        }

        if expectedFailure == nil && failure == nil {
            let applied = host.applied.value.compactMap { $0 }
            XCTAssertEqual(applied.count, 1, "network settings applied once")
            if let settings = applied.first {
                XCTAssertFalse(settings.tunnelRemoteAddress.isEmpty, "tunnel remote address")
                let addresses = (settings.ipv4Settings?.addresses ?? []) + (settings.ipv6Settings?.addresses ?? [])
                XCTAssertFalse(addresses.isEmpty, "tunnel addresses")
                XCTAssertFalse(settings.dnsSettings?.servers.isEmpty ?? true, "DNS servers")
            }

            let statusData = Locked<Data?>(nil)
            let answered = expectation(description: "status")
            engine.handleAppMessage(TunnelRequest.status.encoded()) { statusData.value = $0; answered.fulfill() }
            wait(for: [answered], timeout: 5)
            guard case .status(let status)? = statusData.value.flatMap(TunnelReply.decode) else {
                return XCTFail("no status reply")
            }
            XCTAssertEqual(status.phase, .running)
            XCTAssertEqual(status.step, .connected)
            XCTAssertTrue(status.tunnelAddressIPv4 != nil || status.tunnelAddressIPv6 != nil, "status has a tunnel address")

            let logData = Locked<Data?>(nil)
            let logged = expectation(description: "log")
            engine.handleAppMessage(TunnelRequest.log(after: 0).encoded()) { logData.value = $0; logged.fulfill() }
            wait(for: [logged], timeout: 5)
            guard case .log(let page)? = logData.value.flatMap(TunnelReply.decode) else {
                return XCTFail("no log reply")
            }
            XCTAssertTrue(page.entries.contains { $0.kind == .event && $0.text == "Connected" }, "event lines")
        }

        let stopped = expectation(description: "stopped")
        engine.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: TunnelEngine.stopGracePeriod + 10)
        XCTAssertTrue(host.cancelled.value.isEmpty, "the tunnel was not cancelled")
        let snapshot = LogSnapshot.read(from: snapshotURL)
        XCTAssertNotNil(snapshot, "snapshot written")
        XCTAssertGreaterThan(snapshot?.entries.count ?? 0, 0, "snapshot has entries")

        // No sign-in value in the engine's log or the snapshot, as given or as changed.
        let leakingEntries = engine.logEntries.filter { entry in secrets.contains { entry.text.contains($0) } }.count
        XCTAssertEqual(leakingEntries, 0, "log entries that contain a sign-in value")
        let leakingLines = (snapshot?.entries ?? []).filter { entry in secrets.contains { entry.text.contains($0) } }.count
        XCTAssertEqual(leakingLines, 0, "snapshot lines that contain a sign-in value")
        if let data = try? Data(contentsOf: snapshotURL), let raw = String(data: data, encoding: .utf8) {
            XCTAssertFalse(secrets.contains { raw.contains($0) }, "the snapshot file contains a sign-in value")
        }
    }
}
