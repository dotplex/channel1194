import AppCore
import CryptoKit
import Foundation
import XCTest

@testable import ImportServer

/// The session following the network, with a stand-in for the path and the address, and
/// the failures that the test mode's listening options produce.
@MainActor
final class NetworkChangeTests: XCTestCase {
    private var session: ImportSession!
    private let address = AddressBox("192.0.2.23")
    private let path = FakePath()

    override func tearDown() async throws {
        session?.stop()
        session = nil
    }

    /// A session on 127.0.0.1 that shows the address in `address` and follows `path`.
    private func makeSession() -> ImportSession {
        var options = ImportSession.Options()
        let address = address
        options.address = { address.value.flatMap { NetworkAddress($0) } }
        options.observePath = { [path] onChange in path.observe(onChange) }
        options.server.preferredPorts = []
        options.server.loopbackOnly = .ipv4
        return ImportSession(appName: "Example App", deviceName: "Den", options: options)
    }

    private func startWaiting() async throws -> (invitation: ImportSession.Invitation, port: UInt16) {
        session = makeSession()
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || isFailed(session.state) }
        let invitation = try XCTUnwrap(session.invitation, "\(session.state)")
        let port = try XCTUnwrap(URLComponents(string: invitation.address)?.port)
        return (invitation, UInt16(port))
    }

    private func post(_ body: Data, port: UInt16, host: String) async throws -> RawResponse {
        let request = rawRequest("POST", "/upload", host: host, headers: ["Content-Type: application/octet-stream"], body: body)
        let result = await RawSocket.exchange(port: port, request)
        return try XCTUnwrap(result.flatMap { RawResponse($0.data) })
    }

    private func upload(publicKey: Data, code: String, port: UInt16, host: String) async throws -> (RawResponse, SymmetricKey) {
        let sealed = try TestSender.seal(publicKey: publicKey, code: code,
                                         message: UploadMessage(file: Data(Profiles.good.utf8), fileName: "home.ovpn", typedName: ""))
        return (try await post(sealed.body, port: port, host: host), sealed.answerKey)
    }

    private func isListening(_ port: UInt16) async -> Bool {
        await Task.detached { RawSocket(port: port, timeout: 1) != nil }.value
    }

    // MARK: Address

    /// A new address: a new invitation with the same code and key pair; a page from the old
    /// address still loads and its upload is accepted.
    func testNewAddressKeepsCodeAndKey() async throws {
        let (first, port) = try await startWaiting()
        XCTAssertEqual(first.address, "http://192.0.2.23:\(port)")
        let key = try XCTUnwrap(session.currentPublicKey())
        XCTAssertEqual(path.activeCount, 1)

        address.value = "192.0.2.24"
        path.change()
        await waitUntil("the new address is shown") { session.invitation?.address == "http://192.0.2.24:\(port)" }
        let second = try XCTUnwrap(session.invitation)
        XCTAssertEqual(second.code, first.code)
        XCTAssertEqual(session.currentPublicKey(), key)
        XCTAssertEqual(second.qrText, "http://192.0.2.24:\(port)#\(first.code)")

        // A change that leaves the address as it is changes nothing.
        path.change()
        await Task.yield()
        XCTAssertEqual(session.invitation, second)

        // The page loaded from the old address.
        let page = await RawSocket.exchange(port: port, rawRequest(host: "192.0.2.23:\(port)"))
        XCTAssertEqual(page.flatMap { RawResponse($0.data) }?.status, 200)
        let (response, answerKey) = try await upload(publicKey: key, code: first.code, port: port, host: "192.0.2.23:\(port)")
        XCTAssertEqual(response.status, 200)
        let sealed = try XCTUnwrap(response.json["sealed"] as? String)
        let answer = try TestSender.openAnswer(try XCTUnwrap(Data(base64Encoded: sealed)), key: answerKey)
        XCTAssertEqual(answer["result"] as? String, "accepted")
        guard case .received = session.state else { return XCTFail("state \(session.state)") }
    }

    /// IPv4 gives way to IPv6 and comes back: each is an address change like any other. The
    /// code and the key pair stay, the IPv6 address stands in brackets, and a page from
    /// either address still loads and uploads.
    func testChangeBetweenIPv4AndIPv6KeepsCodeAndKey() async throws {
        let (first, port) = try await startWaiting()
        let key = try XCTUnwrap(session.currentPublicKey())

        address.value = "2001:db8:1::23"
        path.change()
        await waitUntil("the IPv6 address is shown") { session.invitation?.address == "http://[2001:db8:1::23]:\(port)" }
        let second = try XCTUnwrap(session.invitation)
        XCTAssertEqual(second.code, first.code)
        XCTAssertEqual(second.qrText, "http://[2001:db8:1::23]:\(port)#\(first.code)")
        XCTAssertEqual(session.currentPublicKey(), key)

        // The same IPv6 address written differently changes nothing.
        address.value = "2001:0DB8:0001:0:0:0:0:0023"
        path.change()
        await Task.yield()
        XCTAssertEqual(session.invitation, second)

        for host in ["192.0.2.23:\(port)", "[2001:db8:1::23]:\(port)", "[2001:DB8:1:0::23]:\(port)"] {
            let page = await RawSocket.exchange(port: port, rawRequest(host: host))
            XCTAssertEqual(page.flatMap { RawResponse($0.data) }?.status, 200, host)
        }
        let other = await RawSocket.exchange(port: port, rawRequest(host: "[2001:db8:1::24]:\(port)"))
        XCTAssertEqual(other.flatMap { RawResponse($0.data) }?.status, 421)

        // Back to IPv4: the IPv6 address stays accepted, and its page's upload is taken.
        address.value = "192.0.2.23"
        path.change()
        await waitUntil("the IPv4 address is shown") { session.invitation?.address == "http://192.0.2.23:\(port)" }
        XCTAssertEqual(session.invitation?.code, first.code)
        XCTAssertEqual(session.currentPublicKey(), key)
        let (response, answerKey) = try await upload(publicKey: key, code: first.code, port: port,
                                                     host: "[2001:db8:1::23]:\(port)")
        XCTAssertEqual(response.status, 200)
        let sealed = try XCTUnwrap(response.json["sealed"] as? String)
        let answer = try TestSender.openAnswer(try XCTUnwrap(Data(base64Encoded: sealed)), key: answerKey)
        XCTAssertEqual(answer["result"] as? String, "accepted")
    }

    /// The session's first address is IPv6 when the device has no usable IPv4 address.
    func testInvitationWithIPv6Address() async throws {
        address.value = "fd00:db8::23"
        let (invitation, port) = try await startWaiting()
        XCTAssertEqual(invitation.address, "http://[fd00:db8::23]:\(port)")
        XCTAssertEqual(invitation.qrText, "http://[fd00:db8::23]:\(port)#\(invitation.code)")
        let page = await RawSocket.exchange(port: port, rawRequest(host: "[fd00:db8::23]:\(port)"))
        XCTAssertEqual(page.flatMap { RawResponse($0.data) }?.status, 200)
        let old = await RawSocket.exchange(port: port, rawRequest(host: "192.0.2.23:\(port)"))
        XCTAssertEqual(old.flatMap { RawResponse($0.data) }?.status, 421)
    }

    /// No address: the session fails and stops listening; when the address returns it starts
    /// again by itself with a new code and key, and the old page is told that its code
    /// expired.
    func testAddressLostAndBack() async throws {
        let (first, port) = try await startWaiting()
        let oldKey = try XCTUnwrap(session.currentPublicKey())

        address.value = nil
        path.change()
        await waitUntil("the session fails") { session.state == .failed(.noNetworkAddress) }
        XCTAssertNil(session.server)
        let stillListening = await isListening(port)
        XCTAssertFalse(stillListening)
        XCTAssertEqual(path.activeCount, 1, "the path is still followed")

        address.value = "192.0.2.23"
        path.change()
        await waitUntil("the session waits again") { session.invitation != nil }
        let second = try XCTUnwrap(session.invitation)
        let newKey = try XCTUnwrap(session.currentPublicKey())
        XCTAssertNotEqual(newKey, oldKey)
        let newPort = try XCTUnwrap(URLComponents(string: second.address)?.port)

        // The page from before, reaching the new listener, holds the old key.
        let (response, _) = try await upload(publicKey: oldKey, code: first.code, port: UInt16(newPort),
                                             host: "192.0.2.23:\(newPort)")
        XCTAssertEqual(response.status, 410)
        XCTAssertEqual(response.json["error"] as? String, "code-expired")
    }

    /// No address at the start: the session fails, and starts by itself when one appears.
    func testNoAddressAtStartRecoversByItself() async throws {
        address.value = nil
        session = makeSession()
        session.start()
        XCTAssertEqual(session.state, .failed(.noNetworkAddress))
        address.value = "192.0.2.23"
        path.change()
        await waitUntil("the session waits") { session.invitation != nil }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://192.0.2.23:") == true)
    }

    /// The address changes while the listener is still starting: the invitation shows the
    /// new one.
    func testNewAddressWhileStarting() async throws {
        session = makeSession()
        session.start()
        XCTAssertEqual(session.state, .starting)
        address.value = "192.0.2.24"
        path.change()
        await waitUntil("the session waits") { session.invitation != nil }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://192.0.2.24:") == true)
    }

    // MARK: Listener

    /// The listener fails after it was ready: the session fails; Try Again starts it again.
    func testListenerFailsAfterReady() async throws {
        let (_, port) = try await startWaiting()
        session.server?.cancelListenerForTesting()
        await waitUntil("the session fails") { session.state == .failed(.couldNotListen) }
        XCTAssertNil(session.server)
        let stillListening = await isListening(port)
        XCTAssertFalse(stillListening)

        // Losing the address as well says so, and its return starts the session again.
        address.value = nil
        path.change()
        XCTAssertEqual(session.state, .failed(.noNetworkAddress))
        address.value = "192.0.2.23"
        path.change()
        await waitUntil("the session waits") { session.invitation != nil }
        session.server?.cancelListenerForTesting()
        await waitUntil("the session fails again") { session.state == .failed(.couldNotListen) }

        // A path change with an address leaves it to the user.
        path.change()
        XCTAssertEqual(session.state, .failed(.couldNotListen))
        session.start()
        await waitUntil("the session waits") { session.invitation != nil }
    }

    /// A profile under review stays when the listener or the address goes; the next round
    /// starts the session again.
    func testProfileUnderReviewSurvives() async throws {
        let (first, port) = try await startWaiting()
        let key = try XCTUnwrap(session.currentPublicKey())
        _ = try await upload(publicKey: key, code: first.code, port: port, host: "192.0.2.23:\(port)")
        guard case .received(let candidate) = session.state else { return XCTFail("state \(session.state)") }

        session.server?.cancelListenerForTesting()
        await waitUntil("the listener is gone") { session.server == nil }
        XCTAssertEqual(session.state, .received(candidate))
        address.value = nil
        path.change()
        XCTAssertEqual(session.state, .received(candidate))

        // The next round finds no address, then follows the path as usual.
        session.startNewRound()
        XCTAssertEqual(session.state, .failed(.noNetworkAddress))
        address.value = "192.0.2.25"
        path.change()
        await waitUntil("the session waits") { session.invitation != nil }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://192.0.2.25:") == true)

        // Losing the address during a review with a running listener keeps the profile too.
        let second = try XCTUnwrap(session.invitation)
        let secondPort = try XCTUnwrap(URLComponents(string: second.address)?.port)
        let secondKey = try XCTUnwrap(session.currentPublicKey())
        _ = try await upload(publicKey: secondKey, code: second.code, port: UInt16(secondPort), host: "192.0.2.25:\(secondPort)")
        guard case .received(let another) = session.state else { return XCTFail("state \(session.state)") }
        address.value = nil
        path.change()
        XCTAssertEqual(session.state, .received(another))
        XCTAssertNil(session.server)
    }

    // MARK: Stop

    /// After stop() nothing observes or listens, and a late report changes nothing.
    func testStopEndsObservingAndListening() async throws {
        let (_, port) = try await startWaiting()
        session.stop()
        XCTAssertEqual(path.activeCount, 0)
        XCTAssertEqual(path.cancelCount, 1)
        let stillListening = await isListening(port)
        XCTAssertFalse(stillListening)
        address.value = "192.0.2.99"
        path.reportToEnded()
        XCTAssertEqual(session.state, .stopped)

        // Started again, the session observes once more, with one observer.
        session.start()
        XCTAssertEqual(path.activeCount, 1)
        await waitUntil("the session waits") { session.invitation != nil }
        session.stop()
        XCTAssertEqual(path.activeCount, 0)
    }

    /// The real observer starts and stops without a network change.
    func testRealObserverStartsAndStops() async throws {
        var options = ImportSession.Options()
        options.address = { .of("192.0.2.23") }
        options.server.preferredPorts = []
        options.server.loopbackOnly = .ipv4
        session = ImportSession(appName: "Example App", deviceName: "Den", options: options)
        session.start()
        await waitUntil("the session waits") { session.invitation != nil }
        // The monitor's first report arrives and changes nothing.
        let invitation = session.invitation
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(session.invitation, invitation)
        session.stop()
        XCTAssertEqual(session.state, .stopped)
    }

    // MARK: Listening options

    func testLoopbackOnly() async throws {
        session = ImportSession(appName: "Example App", deviceName: "Den", listening: .loopbackOnly)
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || isFailed(session.state) }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://127.0.0.1:") == true, "\(session.state)")
    }

    func testLoopbackIPv6Only() async throws {
        session = ImportSession(appName: "Example App", deviceName: "Den", listening: .loopbackIPv6Only)
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || isFailed(session.state) }
        let address = try XCTUnwrap(session.invitation?.address, "\(session.state)")
        XCTAssertTrue(address.hasPrefix("http://[::1]:"), address)
        let port = try XCTUnwrap(URLComponents(string: address)?.port)
        let page = await RawSocket.exchange(port: UInt16(port), rawRequest(host: "[::1]:\(port)"), ipv6: true)
        XCTAssertEqual(page.flatMap { RawResponse($0.data) }?.status, 200)
        // Nothing listens on 127.0.0.1 at that port.
        let overIPv4 = await Task.detached { RawSocket(port: UInt16(port), timeout: 1) != nil }.value
        XCTAssertFalse(overIPv4)
    }

    func testFirstStartWithoutAddress() async throws {
        session = ImportSession(appName: "Example App", deviceName: "Den",
                                listening: .loopbackOnlyAfterFailure(.noNetworkAddress))
        session.start()
        XCTAssertEqual(session.state, .failed(.noNetworkAddress))
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || isFailed(session.state) }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://127.0.0.1:") == true, "\(session.state)")
    }

    func testFirstStartCannotListen() async throws {
        session = ImportSession(appName: "Example App", deviceName: "Den",
                                listening: .loopbackOnlyAfterFailure(.couldNotListen))
        session.start()
        await waitUntil("the session fails") { session.state != .starting }
        XCTAssertEqual(session.state, .failed(.couldNotListen))
        XCTAssertNil(session.server)
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || isFailed(session.state) }
        XCTAssertTrue(session.invitation?.address.hasPrefix("http://127.0.0.1:") == true, "\(session.state)")
    }

    /// Without a fallback to any port and no preferred port, the server cannot start.
    func testServerWithoutPortsFails() async {
        var configuration = HTTPServer.Configuration()
        configuration.preferredPorts = []
        configuration.fallsBackToAnyPort = false
        configuration.loopbackOnly = .ipv4
        let server = HTTPServer(configuration: configuration) { _ in .bare(status: 200) }
        do {
            _ = try await server.start()
            XCTFail("the server started")
        } catch {}
        server.stop()
    }

    /// The failure handler is called for a failure after the start, not for a stop.
    func testServerReportsFailureAfterStartOnly() async throws {
        var configuration = HTTPServer.Configuration()
        configuration.preferredPorts = []
        configuration.loopbackOnly = .ipv4
        let failures = Counter()
        let server = HTTPServer(configuration: configuration, onFailure: { failures.increment() }) { _ in .bare(status: 200) }
        _ = try await server.start()
        server.cancelListenerForTesting()
        await waitUntil("the failure is reported") { failures.value == 1 }

        let stopped = HTTPServer(configuration: configuration, onFailure: { failures.increment() }) { _ in .bare(status: 200) }
        _ = try await stopped.start()
        stopped.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(failures.value, 1)
    }
}

private func isFailed(_ state: ImportSession.State) -> Bool {
    if case .failed = state { return true }
    return false
}

/// An address that the tests change.
final class AddressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    init(_ value: String?) {
        stored = value
    }

    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A count that the server's queue raises.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}

/// The network path, changed by the tests.
@MainActor
final class FakePath {
    private final class Observer: PathObserving {
        let onChange: @MainActor () -> Void
        var isCancelled = false
        let path: FakePath

        init(path: FakePath, onChange: @escaping @MainActor () -> Void) {
            self.path = path
            self.onChange = onChange
        }

        func cancel() {
            guard !isCancelled else { return }
            isCancelled = true
            path.cancelCount += 1
        }
    }

    private var observers: [Observer] = []
    private(set) var cancelCount = 0

    var activeCount: Int { observers.filter { !$0.isCancelled }.count }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> any PathObserving {
        let observer = Observer(path: self, onChange: onChange)
        observers.append(observer)
        return observer
    }

    /// Reports a change to every observer that has not been cancelled.
    func change() {
        for observer in observers where !observer.isCancelled { observer.onChange() }
    }

    /// Delivers a report to the observers that were cancelled, as a report already queued
    /// when the session stopped would arrive.
    func reportToEnded() {
        for observer in observers where observer.isCancelled { observer.onChange() }
    }
}
