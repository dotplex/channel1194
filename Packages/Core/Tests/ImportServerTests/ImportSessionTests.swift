import AppCore
import CryptoKit
import Foundation
import Shared
import XCTest

@testable import ImportServer

/// The session's states and the upload over HTTP, with CryptoKit as the sender.
@MainActor
final class ImportSessionTests: XCTestCase {
    private var session: ImportSession!
    private var port: UInt16 = 0
    private var host: String { "127.0.0.1:\(port)" }

    override func tearDown() async throws {
        session?.stop()
        session = nil
    }

    private let clock = TestClock()

    private func start(tap: HTTPServer.Tap? = nil, code: String? = nil) async throws {
        (session, port) = try await startedSession(tap: tap, code: code, clock: clock)
    }

    private func post(_ body: Data) async throws -> RawResponse {
        let request = rawRequest("POST", "/upload", host: host, headers: ["Content-Type: application/octet-stream"], body: body)
        let result = await RawSocket.exchange(port: port, request)
        return try XCTUnwrap(result.flatMap { RawResponse($0.data) })
    }

    /// Seals `file` for the current key and code (or `code`) and posts it.
    private func upload(_ file: Data, fileName: String = "home.ovpn", typedName: String = "",
                        code: String? = nil, publicKey: Data? = nil) async throws -> (RawResponse, SymmetricKey) {
        let key = try XCTUnwrap(publicKey ?? session.currentPublicKey())
        let code = try code ?? XCTUnwrap(session.invitation?.code)
        let sealed = try TestSender.seal(publicKey: key, code: code,
                                         message: UploadMessage(file: file, fileName: fileName, typedName: typedName))
        return (try await post(sealed.body), sealed.answerKey)
    }

    private func answer(_ response: RawResponse, key: SymmetricKey) throws -> [String: Any] {
        XCTAssertEqual(response.status, 200)
        let sealed = try XCTUnwrap(response.json["sealed"] as? String)
        return try TestSender.openAnswer(try XCTUnwrap(Data(base64Encoded: sealed)), key: key)
    }

    private func wrongCode() throws -> String {
        let code = try XCTUnwrap(session.invitation?.code)
        return code == "000000" ? "000001" : "000000"
    }

    // MARK: States

    func testStartWaitStop() async throws {
        try await start()
        let invitation = try XCTUnwrap(session.invitation)
        XCTAssertEqual(invitation.address, "http://127.0.0.1:\(port)")
        XCTAssertEqual(invitation.code.count, 6)
        XCTAssertEqual(invitation.qrText, "http://127.0.0.1:\(port)#\(invitation.code)")
        // start() while running changes nothing.
        session.start()
        XCTAssertEqual(session.invitation, invitation)
        session.stop()
        XCTAssertEqual(session.state, .stopped)
        XCTAssertNil(session.currentPublicKey())
    }

    func testNoAddress() async {
        var options = ImportSession.Options()
        options.address = { nil }
        let session = ImportSession(appName: "Example App", deviceName: "Den", options: options)
        session.start()
        XCTAssertEqual(session.state, .failed(.noNetworkAddress))
        session.stop()
        XCTAssertEqual(session.state, .stopped)
    }

    func testStopWhileStarting() async throws {
        var options = ImportSession.Options()
        options.address = { .loopbackIPv4 }
        options.server.preferredPorts = []
        options.server.loopbackOnly = .ipv4
        let session = ImportSession(appName: "Example App", deviceName: "Den", options: options)
        session.start()
        XCTAssertEqual(session.state, .starting)
        session.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.state, .stopped)
    }

    func testPreferredPortTakenFallsBack() async throws {
        try await start()
        var options = ImportSession.Options()
        options.address = { .loopbackIPv4 }
        options.server.preferredPorts = [port]
        options.server.loopbackOnly = .ipv4
        let second = ImportSession(appName: "Example App", deviceName: "Den", options: options)
        second.start()
        await waitUntil("the second session waits") { second.invitation != nil || second.state == .failed(.couldNotListen) }
        let address = try XCTUnwrap(second.invitation?.address)
        XCTAssertNotEqual(address, "http://127.0.0.1:\(port)")
        second.stop()
    }

    private func entry(_ name: String, _ address: String, flags: Int32 = Int32(IFF_UP | IFF_RUNNING),
                       file: StaticString = #filePath, line: UInt = #line) -> LocalAddress.Interface {
        LocalAddress.Interface(name: name, address: .of(address, file: file, line: line), flags: flags)
    }

    private func chosen(_ list: [LocalAddress.Interface]) -> String? {
        LocalAddress.choose(from: list)?.text
    }

    func testAddressChoice() {
        let up = Int32(IFF_UP | IFF_RUNNING)
        let list = [
            entry("lo0", "127.0.0.1", flags: up | Int32(IFF_LOOPBACK)),
            entry("utun3", "198.51.100.2", flags: up | Int32(IFF_POINTOPOINT)),
            entry("bridge100", "192.0.2.200"),
            entry("en1", "192.0.2.24"),
            entry("en0", "169.254.3.4"),
            entry("en0", "192.0.2.23"),
            entry("en2", "192.0.2.25", flags: Int32(IFF_UP)),
        ]
        XCTAssertEqual(chosen(list), "192.0.2.23")
        XCTAssertNil(chosen(Array(list.prefix(3))))
        XCTAssertEqual(chosen([entry("eth0", "192.0.2.9")]), "192.0.2.9")
        XCTAssertEqual(chosen([entry("en10", "192.0.2.10"), entry("en2", "192.0.2.2")]), "192.0.2.2")
        XCTAssertNil(chosen([entry("en0", "0.0.0.0"), entry("en0", "127.0.0.2")]))
        // The real list does not crash and gives an address or none.
        _ = LocalAddress.primaryAddress()
    }

    /// The address that the system's IPv4 translation puts on the interface is never shown;
    /// any other usable IPv4 address still wins over IPv6.
    func testTranslationAddressIsNotChosen() {
        XCTAssertNil(chosen([entry("en0", "192.0.0.2")]))
        XCTAssertNil(chosen([entry("en0", "192.0.0.4"), entry("en0", "192.0.0.255")]))
        XCTAssertEqual(chosen([entry("en0", "192.0.0.2"), entry("en0", "2001:db8:1::23")]), "2001:db8:1::23")
        XCTAssertEqual(chosen([entry("en0", "2001:db8:1::23"), entry("en1", "192.0.2.24")]), "192.0.2.24")
        XCTAssertEqual(chosen([entry("en0", "192.0.1.2")]), "192.0.1.2")
    }

    func testIPv6AddressChoice() {
        let up = Int32(IFF_UP | IFF_RUNNING)
        // Only link-local IPv4 and a global IPv6 address: the IPv6 address.
        XCTAssertEqual(chosen([entry("en0", "169.254.3.4"), entry("en0", "fe80::1"), entry("en0", "2001:db8:1::23")]),
                       "2001:db8:1::23")
        // Unique local before global, on the same interface, in either order of the list.
        XCTAssertEqual(chosen([entry("en0", "2001:db8:1::23"), entry("en0", "fd00:db8::23")]), "fd00:db8::23")
        XCTAssertEqual(chosen([entry("en0", "fd00:db8::23"), entry("en0", "2001:db8:1::23")]), "fd00:db8::23")
        XCTAssertEqual(chosen([entry("en0", "fc00:db8::5")]), "fc00:db8::5")
        // Two of the same kind: the first in the list.
        XCTAssertEqual(chosen([entry("en0", "2001:db8:1::23"), entry("en0", "2001:db8:1::24")]), "2001:db8:1::23")
        // The interface comes first: en* by number, then the others.
        XCTAssertEqual(chosen([entry("en1", "fd00:db8::1"), entry("en0", "2001:db8:1::23")]), "2001:db8:1::23")
        XCTAssertEqual(chosen([entry("eth0", "fd00:db8::1"), entry("en3", "2001:db8:1::23")]), "2001:db8:1::23")
        XCTAssertEqual(chosen([entry("eth0", "2001:db8:1::23")]), "2001:db8:1::23")
        // Never shown: link-local, loopback, unspecified, multicast, IPv4-mapped and
        // -compatible, site-local and other reserved space, and anything on loopback,
        // point-to-point, virtual or stopped interfaces.
        let never = [
            entry("en0", "fe80::1"), entry("en0", "febf::1"), entry("en0", "::1"), entry("en0", "::"),
            entry("en0", "ff02::1"), entry("en0", "ff05::2"), entry("en0", "::ffff:192.0.2.23"),
            entry("en0", "::192.0.2.23"), entry("en0", "fec0::1"), entry("en0", "4000::1"), entry("en0", "100::1"),
            entry("lo0", "fd00:db8::1", flags: up | Int32(IFF_LOOPBACK)),
            entry("en5", "2001:db8:5::1", flags: up | Int32(IFF_POINTOPOINT)),
            entry("utun2", "fd00:db8:2::1"), entry("ipsec0", "2001:db8:3::1"), entry("awdl0", "2001:db8:4::1"),
            entry("llw0", "fd00:db8:6::1"), entry("bridge100", "2001:db8:7::1"), entry("ap1", "fd00:db8:8::1"),
            entry("anpi0", "fd00:db8:9::1"), entry("gif0", "2001:db8:a::1"), entry("stf0", "2002:c000:0201::1"),
            entry("ppp0", "2001:db8:b::1"),
            entry("en2", "2001:db8:c::1", flags: Int32(IFF_UP)),
            entry("en0", "169.254.3.4"), entry("en0", "127.0.0.1"),
        ]
        XCTAssertNil(chosen(never))
        XCTAssertNil(chosen([]))
        XCTAssertEqual(chosen(never + [entry("en7", "2001:db8:d::1")]), "2001:db8:d::1")
    }

    /// The canonical text form, the URL form and the QR text.
    func testAddressForms() throws {
        let long = NetworkAddress.of("2001:0DB8:85A3:08D3:1319:8A2E:0370:7348")
        XCTAssertEqual(long.text, "2001:db8:85a3:8d3:1319:8a2e:370:7348")
        XCTAssertEqual(NetworkAddress.of("2001:db8:0:0:0:0:0:1").text, "2001:db8::1")
        XCTAssertEqual(NetworkAddress.of("2001:db8:0:1:0:0:0:1").text, "2001:db8:0:1::1")
        XCTAssertEqual(NetworkAddress.of("fd00:db8:0:0:1:0:0:1").text, "fd00:db8::1:0:0:1")
        XCTAssertEqual(long.family, .ipv6)
        XCTAssertEqual(long.urlHost, "[2001:db8:85a3:8d3:1319:8a2e:370:7348]")
        XCTAssertEqual(NetworkAddress.of("192.0.2.23").urlHost, "192.0.2.23")
        XCTAssertEqual(NetworkAddress.of("192.0.2.23").family, .ipv4)
        XCTAssertEqual(NetworkAddress.of("2001:db8::1"), NetworkAddress.of("2001:DB8:0::0:1"))
        for bad in ["", "192.0.2", "192.0.2.256", "[2001:db8::1]", "fe80::1%en0", "2001:db8::g", "example.net"] {
            XCTAssertNil(NetworkAddress(bad), bad)
        }

        let ipv6 = ImportSession.Invitation(address: .of("2001:db8::23"), port: 8080, code: "482913")
        XCTAssertEqual(ipv6.address, "http://[2001:db8::23]:8080")
        XCTAssertEqual(ipv6.qrText, "http://[2001:db8::23]:8080#482913")
        let ipv4 = ImportSession.Invitation(address: .of("192.0.2.23"), port: 8080, code: "482913")
        XCTAssertEqual(ipv4.address, "http://192.0.2.23:8080")
        XCTAssertEqual(ipv4.qrText, "http://192.0.2.23:8080#482913")
        XCTAssertNotNil(QRCodeImage.make(for: ImportSession.Invitation(address: long, port: 65535, code: "482913").qrText,
                                         moduleSize: 4))
    }

    /// Where a long address breaks onto a second line.
    func testAddressLines() throws {
        let longest = try XCTUnwrap(ImportSession.Invitation.lines(of: "http://[2001:db8:85a3:8d3:1319:8a2e:370:7348]:65535"))
        XCTAssertEqual(longest.first, "http://[2001:db8:85a3:8d3:")
        XCTAssertEqual(longest.second, "1319:8a2e:370:7348]:65535")
        let padded = try XCTUnwrap(ImportSession.Invitation.lines(of: "http://[2001:0db8:85a3:08d3:1319:8a2e:0370:7348]:65535"))
        XCTAssertEqual(padded.first, "http://[2001:0db8:85a3:08d3:")
        XCTAssertEqual(padded.second, "1319:8a2e:0370:7348]:65535")
        // Never inside "::".
        let compressed = try XCTUnwrap(ImportSession.Invitation.lines(of: "http://[2001:db8::8a2e:370:7348]:8080"))
        XCTAssertEqual(compressed.first, "http://[2001:db8::8a2e:")
        XCTAssertEqual(compressed.second, "370:7348]:8080")
        XCTAssertNil(ImportSession.Invitation.lines(of: "http://[::1]:8080"))
        XCTAssertNil(ImportSession.Invitation.lines(of: "http://[2001::1]:8080"))
        XCTAssertNil(ImportSession.Invitation.lines(of: "http://192.168.200.208:58080"))
        XCTAssertNil(ImportSession.Invitation.lines(of: ""))
    }

    func testQRCode() throws {
        let image = try XCTUnwrap(QRCodeImage.make(for: "http://192.0.2.23:8080#482913", moduleSize: 4))
        XCTAssertEqual(image.width, image.height)
        XCTAssertGreaterThanOrEqual(image.width, (21 + 8) * 4)
        XCTAssertEqual(image.width % 4, 0)
        XCTAssertNil(QRCodeImage.make(for: String(repeating: "x", count: 5000)))
    }

    // MARK: Uploads

    func testAcceptedUpload() async throws {
        try await start()
        let (response, key) = try await upload(Data(Profiles.good.utf8), fileName: "home.ovpn", typedName: "Home")
        XCTAssertEqual(try answer(response, key: key) as NSDictionary, ["result": "accepted"])
        guard case .received(let candidate) = session.state else { return XCTFail("state \(session.state)") }
        XCTAssertEqual(candidate.name, "Home")
        XCTAssertEqual(candidate.serverHost, "vpn.example.net")
        XCTAssertEqual(candidate.serverPort, 1194)
        XCTAssertEqual(candidate.text, Profiles.good)
        // The page now says that a profile was received.
        XCTAssertNil(session.currentPublicKey())
    }

    func testSecondUploadAfterAcceptance() async throws {
        try await start()
        let key = try XCTUnwrap(session.currentPublicKey())
        let code = try XCTUnwrap(session.invitation?.code)
        let sealed = try TestSender.seal(publicKey: key, code: code,
                                         message: UploadMessage(file: Data(Profiles.good.utf8), fileName: "a.ovpn", typedName: ""))
        let first = try await post(sealed.body)
        XCTAssertEqual(try answer(first, key: sealed.answerKey)["result"] as? String, "accepted")
        let second = try await post(sealed.body)
        XCTAssertEqual(second.status, 409)
        XCTAssertEqual(second.json["error"] as? String, "already-received")
        // A new round takes uploads again, with a new key and code; the old upload is stale.
        session.startNewRound()
        let invitation = try XCTUnwrap(session.invitation)
        XCTAssertNotEqual(try XCTUnwrap(session.currentPublicKey()), key)
        let replay = try await post(sealed.body)
        XCTAssertEqual(replay.json["error"] as? String, "code-expired")
        let (fresh, freshKey) = try await upload(Data(Profiles.good.utf8), code: invitation.code)
        XCTAssertEqual(try answer(fresh, key: freshKey)["result"] as? String, "accepted")
    }

    func testWrongCodeThenNewInvitation() async throws {
        try await start()
        let first = try XCTUnwrap(session.invitation)
        let oldKey = try XCTUnwrap(session.currentPublicKey())
        let wrong = try wrongCode()
        for attempt in 1...4 {
            let (response, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
            XCTAssertEqual(response.status, 403, "attempt \(attempt)")
            XCTAssertEqual(response.json["error"] as? String, "wrong-code")
            XCTAssertEqual(session.invitation, first)
        }
        // The fifth failure discards the key pair and the code.
        let (fifth, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
        XCTAssertEqual(fifth.status, 410)
        XCTAssertEqual(fifth.json["error"] as? String, "code-expired")
        XCTAssertNotNil(session.invitation)
        XCTAssertNotEqual(try XCTUnwrap(session.currentPublicKey()), oldKey)
        // A sixth attempt from the old page, even with the right old code, is told to reload.
        let (sixth, _) = try await upload(Data(Profiles.good.utf8), code: first.code, publicKey: oldKey)
        XCTAssertEqual(sixth.status, 410)
        XCTAssertEqual(sixth.json["error"] as? String, "code-expired")
        // The new code works after the pause.
        clock.advance(by: .seconds(2))
        let (good, key) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(good, key: key)["result"] as? String, "accepted")
    }

    // MARK: Pause after failed attempts

    /// Sends five uploads with a wrong code, which end the round.
    private func endRoundWithWrongCodes(file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try XCTUnwrap(session.currentPublicKey(), file: file, line: line)
        let wrong = try wrongCode()
        for attempt in 1...UploadProtocol.maximumFailedAttempts {
            let (response, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
            let last = attempt == UploadProtocol.maximumFailedAttempts
            XCTAssertEqual(response.status, last ? 410 : 403, "attempt \(attempt)", file: file, line: line)
        }
        XCTAssertNotEqual(try XCTUnwrap(session.currentPublicKey(), file: file, line: line), before, file: file, line: line)
    }

    /// Asserts that an upload with the right code is refused for the pause and is not
    /// counted, and that it is taken again exactly when `pause` has passed.
    private func assertPaused(for pause: Duration, file: StaticString = #filePath, line: UInt = #line) async throws {
        let invitation = try XCTUnwrap(session.invitation, file: file, line: line)
        clock.advance(by: pause - .milliseconds(1))
        let (refused, _) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(refused.status, 429, "\(pause)", file: file, line: line)
        XCTAssertEqual(refused.json["error"] as? String, "too-many-attempts", "\(pause)", file: file, line: line)
        XCTAssertEqual(session.invitation, invitation, file: file, line: line)
        clock.advance(by: .milliseconds(1))
    }

    func testPauseGrowsWithEachRoundEndedByWrongCodes() async throws {
        try await start()
        let expected: [Duration] = [2, 4, 8, 16, 32, 60, 60].map { .seconds($0) }
        XCTAssertEqual((1...7).map { ImportSession.pause(afterExhaustedRounds: $0) }, expected)
        for pause in expected {
            try await endRoundWithWrongCodes()
            try await assertPaused(for: pause)
        }
        let (good, key) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(good, key: key)["result"] as? String, "accepted")
    }

    func testUploadsDuringThePauseAreNotCounted() async throws {
        try await start()
        let oldKey = try XCTUnwrap(session.currentPublicKey())
        let oldCode = try XCTUnwrap(session.invitation?.code)
        try await endRoundWithWrongCodes()
        let invitation = try XCTUnwrap(session.invitation)
        let wrong = try wrongCode()
        // More than five wrong codes during the pause: refused, not opened, not counted.
        for attempt in 1...8 {
            let (response, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
            XCTAssertEqual(response.status, 429, "attempt \(attempt)")
            XCTAssertEqual(response.json["error"] as? String, "too-many-attempts")
        }
        // A page loaded before the round changed is still told to reload.
        let (stale, _) = try await upload(Data(Profiles.good.utf8), code: oldCode, publicKey: oldKey)
        XCTAssertEqual(stale.json["error"] as? String, "code-expired")
        XCTAssertEqual(session.invitation, invitation)

        // After the pause the round still has all five attempts.
        clock.advance(by: .seconds(2))
        for attempt in 1...4 {
            let (response, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
            XCTAssertEqual(response.status, 403, "attempt \(attempt)")
            XCTAssertEqual(response.json["error"] as? String, "wrong-code")
        }
        XCTAssertEqual(session.invitation, invitation)
        let (good, key) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(good, key: key)["result"] as? String, "accepted")
    }

    func testAcceptedProfileAndStopResetThePause() async throws {
        try await start()
        try await endRoundWithWrongCodes()
        try await assertPaused(for: .seconds(2))
        try await endRoundWithWrongCodes()
        try await assertPaused(for: .seconds(4))
        let (good, key) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(good, key: key)["result"] as? String, "accepted")

        // After an accepted profile the pause starts again at two seconds.
        session.startNewRound()
        try await endRoundWithWrongCodes()
        try await assertPaused(for: .seconds(2))
        try await endRoundWithWrongCodes()

        // Nor does it outlive the session: after a stop, uploads are taken at once.
        session.stop()
        session.start()
        await waitUntil("the session waits") { session.invitation != nil }
        port = UInt16(try XCTUnwrap(URLComponents(string: try XCTUnwrap(session.invitation?.address))?.port))
        let (fresh, freshKey) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(fresh, key: freshKey)["result"] as? String, "accepted")
    }

    func testChangedByte() async throws {
        try await start()
        let key = try XCTUnwrap(session.currentPublicKey())
        let code = try XCTUnwrap(session.invitation?.code)
        var body = try TestSender.seal(publicKey: key, code: code,
                                       message: UploadMessage(file: Data(Profiles.good.utf8), fileName: "", typedName: "")).body
        body[body.count / 2] ^= 0x80
        let response = try await post(body)
        XCTAssertEqual(response.status, 403)
        XCTAssertEqual(response.json["error"] as? String, "wrong-code")
        guard case .waiting = session.state else { return XCTFail("state \(session.state)") }
    }

    func testMalformedUpload() async throws {
        try await start()
        let response = try await post(Data(repeating: 1, count: 40))
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(response.json["error"] as? String, "bad-request")
    }

    func testEveryRefusal() async throws {
        try await start()
        let invitation = try XCTUnwrap(session.invitation)
        for profile in Profiles.refused {
            let (response, key) = try await upload(profile.data)
            let object = try answer(response, key: key)
            XCTAssertEqual(object["result"] as? String, "refused", profile.name)
            XCTAssertEqual(object["reason"] as? String, profile.reason, profile.name)
            if profile.reason == "refers-to-files" {
                XCTAssertEqual(object["files"] as? [String], ["ca.crt", "client.crt", "client.key"])
            }
            if profile.reason == "unreadable" {
                XCTAssertFalse((object["message"] as? String ?? "").isEmpty)
            }
            if profile.reason == "certificate-expired" {
                XCTAssertEqual(object["expiry"] as? String, "2025-02-22T12:00:00Z")
            }
            if profile.reason == "unusable-directives" {
                XCTAssertEqual(object["directives"] as? [String], ["topology", "verify-hash"])
            }
        }
        // Refusals neither use up the code nor count as failed attempts.
        XCTAssertEqual(session.invitation, invitation)
        let (good, key) = try await upload(Data(Profiles.good.utf8))
        XCTAssertEqual(try answer(good, key: key)["result"] as? String, "accepted")
    }

    func testBodyAboveTheLimit() async throws {
        try await start()
        let size = UploadProtocol.maximumBodyLength + 2048
        let request = rawRequest("POST", "/upload", host: host, headers: ["Content-Type: application/octet-stream"],
                                 body: Data(count: 1)).dropLast(1 + 21)
        let header = Data("Content-Length: \(size)\r\n\r\n".utf8)
        let result = await RawSocket.exchange(port: port, request + header)
        XCTAssertEqual(result.flatMap { RawResponse($0.data) }?.status, 413)
    }

    func testRawBytesHoldNoSecret() async throws {
        let recorder = ByteRecorder()
        try await start(tap: recorder.tap, code: secretTestCode)
        let code = try XCTUnwrap(session.invitation?.code)
        _ = await RawSocket.exchange(port: port, rawRequest(host: host))
        let (response, key) = try await upload(Data(Profiles.good.utf8), fileName: "secret-file-name.ovpn",
                                               typedName: "Typed Secret Name")
        XCTAssertEqual(try answer(response, key: key)["result"] as? String, "accepted")
        assertNoSecrets(in: recorder.all, profile: Profiles.good, names: ["secret-file-name", "Typed Secret Name"], code: code)
    }

    // MARK: Sign-in details

    /// Seals sign-in details for the key and code of the profile upload (or others) and
    /// posts them.
    private func sendCredentials(_ credentials: CredentialsMessage, publicKey: Data, code: String) async throws
        -> (RawResponse, SymmetricKey) {
        let sealed = try TestSender.seal(publicKey: publicKey, code: code, credentials: credentials)
        return (try await post(sealed.body), sealed.answerKey)
    }

    /// Uploads `profile` in the current round and returns the key and code it was sealed
    /// with, and the answer.
    private func uploadProfile(_ profile: String, typedName: String = "") async throws
        -> (key: Data, code: String, answer: [String: Any]) {
        let key = try XCTUnwrap(session.currentPublicKey())
        let code = try XCTUnwrap(session.invitation?.code)
        let (response, answerKey) = try await upload(Data(profile.utf8), typedName: typedName)
        return (key, code, try answer(response, key: answerKey))
    }

    func testAcceptedAnswerCarriesSignInNeeds() async throws {
        try await start()
        let cases: [(name: String, profile: String, signIn: NSDictionary?, expects: Bool)] = [
            ("certificate", Profiles.good, nil, false),
            ("user name and password", Profiles.userNameAndPassword,
             ["userName": true, "password": true, "keyPassword": false, "staticChallenge": false, "savingAllowed": true],
             true),
            ("saving not allowed", Profiles.passwordSaveNotAllowed,
             ["userName": true, "password": true, "keyPassword": false, "staticChallenge": false, "savingAllowed": false],
             true),
            ("fixed user name", Profiles.fixedUserName,
             ["userName": true, "fixedUserName": "alice", "password": true, "keyPassword": false,
              "staticChallenge": false, "savingAllowed": true],
             true),
            ("key password", Profiles.privateKeyPassword,
             ["userName": false, "password": false, "keyPassword": true, "staticChallenge": false, "savingAllowed": true],
             true),
            ("user name, password and key", Profiles.userNameAndPasswordAndKey,
             ["userName": true, "password": true, "keyPassword": true, "staticChallenge": false, "savingAllowed": true],
             true),
            ("static challenge", Profiles.staticChallenge,
             ["userName": true, "password": true, "keyPassword": false, "staticChallenge": true, "savingAllowed": true],
             true),
            ("only the TV asks", Profiles.fixedUserNameChallengeNoSave,
             ["userName": true, "fixedUserName": "alice", "password": true, "keyPassword": false,
              "staticChallenge": true, "savingAllowed": false],
             false),
            ("key password, no saving", Profiles.privateKeyPasswordNoSave,
             ["userName": false, "password": false, "keyPassword": true, "staticChallenge": false, "savingAllowed": false],
             false),
        ]
        for item in cases {
            let (_, _, object) = try await uploadProfile(item.profile)
            XCTAssertEqual(object["result"] as? String, "accepted", item.name)
            XCTAssertEqual(object["signIn"] as? NSDictionary, item.signIn, item.name)
            // Nothing else of the profile, and never the challenge's text.
            XCTAssertEqual(Set(object.keys), item.signIn == nil ? ["result"] : ["result", "signIn"], item.name)
            XCTAssertEqual(session.expectsCredentials, item.expects, item.name)
            XCTAssertNotNil(session.candidate, item.name)
            session.startNewRound()
            XCTAssertFalse(session.expectsCredentials, item.name)
        }
    }

    func testCredentialsAreTakenOnce() async throws {
        try await start()
        XCTAssertFalse(session.expectsCredentials)
        let (key, code, _) = try await uploadProfile(Profiles.userNameAndPasswordAndKey, typedName: "Work")
        XCTAssertTrue(session.expectsCredentials)
        let before = try XCTUnwrap(session.candidate)
        XCTAssertNil(before.credentials)
        // A freshly loaded page gets no key while the profile is under review.
        XCTAssertNil(session.currentPublicKey())

        // A profile while one is under review is still refused as before.
        let (profileAgain, _) = try await upload(Data(Profiles.good.utf8), code: code, publicKey: key)
        XCTAssertEqual(profileAgain.status, 409)
        XCTAssertEqual(profileAgain.json["error"] as? String, "already-received")
        XCTAssertTrue(session.expectsCredentials)

        let credentials = CredentialsMessage(userName: "jane", password: "pässwörd ✓", privateKeyPassword: "")
        let (response, answerKey) = try await sendCredentials(credentials, publicKey: key, code: code)
        XCTAssertEqual(try answer(response, key: answerKey) as NSDictionary, ["result": "accepted"])
        XCTAssertFalse(session.expectsCredentials)
        var expected = before
        expected.credentials = StoredCredentials(userName: "jane", password: "pässwörd ✓", privateKeyPassword: "")
        XCTAssertEqual(session.state, .received(expected))

        // A second time is refused and changes nothing.
        let other = CredentialsMessage(userName: "mallory", password: "other", privateKeyPassword: nil)
        let (second, _) = try await sendCredentials(other, publicKey: key, code: code)
        XCTAssertEqual(second.status, 409)
        XCTAssertEqual(second.json["error"] as? String, "sign-in-not-expected")
        XCTAssertEqual(session.state, .received(expected))
    }

    func testValuesTheProfileDoesNotAskForAreDropped() async throws {
        try await start()
        // The user name is fixed by the profile and saving is not allowed: nothing is kept.
        let (key, code, _) = try await uploadProfile(Profiles.passwordSaveNotAllowed)
        let all = CredentialsMessage(userName: "jane", password: "secret", privateKeyPassword: "key secret")
        let (response, answerKey) = try await sendCredentials(all, publicKey: key, code: code)
        XCTAssertEqual(try answer(response, key: answerKey)["result"] as? String, "accepted")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(userName: "jane"))

        session.startNewRound()
        let (fixedKey, fixedCode, _) = try await uploadProfile(Profiles.fixedUserName)
        let (fixed, fixedAnswerKey) = try await sendCredentials(all, publicKey: fixedKey, code: fixedCode)
        XCTAssertEqual(try answer(fixed, key: fixedAnswerKey)["result"] as? String, "accepted")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(password: "secret"))
    }

    func testUnusableCredentialsAreRefusedAndMayBeSentAgain() async throws {
        try await start()
        let (key, code, _) = try await uploadProfile(Profiles.userNameAndPassword)
        for bad in [CredentialsMessage(userName: "jane\n", password: "secret"),
                    CredentialsMessage(userName: "jane", password: String(repeating: "x", count: 513))] {
            let (response, answerKey) = try await sendCredentials(bad, publicKey: key, code: code)
            XCTAssertEqual(try answer(response, key: answerKey) as NSDictionary,
                           ["result": "refused", "reason": "invalid-sign-in"])
            XCTAssertTrue(session.expectsCredentials)
            XCTAssertNil(session.candidate?.credentials)
        }
        let good = CredentialsMessage(userName: "jane", password: String(repeating: "x", count: 512))
        let (response, answerKey) = try await sendCredentials(good, publicKey: key, code: code)
        XCTAssertEqual(try answer(response, key: answerKey)["result"] as? String, "accepted")
        XCTAssertEqual(session.candidate?.credentials?.password?.count, 512)
    }

    func testCredentialsWithoutAProfileUnderReview() async throws {
        try await start()
        let invitation = try XCTUnwrap(session.invitation)
        let key = try XCTUnwrap(session.currentPublicKey())
        let credentials = CredentialsMessage(userName: "jane", password: "secret")
        let (response, _) = try await sendCredentials(credentials, publicKey: key, code: invitation.code)
        XCTAssertEqual(response.status, 409)
        XCTAssertEqual(response.json["error"] as? String, "sign-in-not-expected")
        // It neither used up the code nor counted as a failed attempt.
        XCTAssertEqual(session.invitation, invitation)

        // Nor for a profile that has nothing to type on the page.
        let (profileKey, code, _) = try await uploadProfile(Profiles.good)
        XCTAssertFalse(session.expectsCredentials)
        let (afterGood, _) = try await sendCredentials(credentials, publicKey: profileKey, code: code)
        XCTAssertEqual(afterGood.json["error"] as? String, "sign-in-not-expected")
        XCTAssertNil(session.candidate?.credentials)
    }

    func testCredentialsAfterTheTVMovedOn() async throws {
        try await start()
        let credentials = CredentialsMessage(userName: "jane", password: "secret")

        // The profile was added on the TV first.
        let (key, code, _) = try await uploadProfile(Profiles.userNameAndPassword)
        session.stopExpectingCredentials()
        XCTAssertFalse(session.expectsCredentials)
        let (late, _) = try await sendCredentials(credentials, publicKey: key, code: code)
        XCTAssertEqual(late.status, 409)
        XCTAssertEqual(late.json["error"] as? String, "sign-in-not-expected")
        XCTAssertNil(session.candidate?.credentials)

        // A new round (Cancel on the TV): the old key is stale.
        session.startNewRound()
        let (secondKey, secondCode, _) = try await uploadProfile(Profiles.userNameAndPassword)
        session.startNewRound()
        XCTAssertFalse(session.expectsCredentials)
        let (stale, _) = try await sendCredentials(credentials, publicKey: secondKey, code: secondCode)
        XCTAssertEqual(stale.status, 410)
        XCTAssertEqual(stale.json["error"] as? String, "code-expired")
        guard case .waiting = session.state else { return XCTFail("state \(session.state)") }

        // The session stopped and started again.
        let (thirdKey, thirdCode, _) = try await uploadProfile(Profiles.userNameAndPassword)
        XCTAssertTrue(session.expectsCredentials)
        session.stop()
        XCTAssertFalse(session.expectsCredentials)
        session.start()
        await waitUntil("the session waits") { session.invitation != nil }
        port = UInt16(try XCTUnwrap(URLComponents(string: try XCTUnwrap(session.invitation?.address))?.port))
        let (afterStop, _) = try await sendCredentials(credentials, publicKey: thirdKey, code: thirdCode)
        XCTAssertEqual(afterStop.json["error"] as? String, "code-expired")
    }

    func testFifthWrongCodeEndsTheCredentialsStep() async throws {
        try await start()
        let (key, code, _) = try await uploadProfile(Profiles.userNameAndPassword)
        let wrong = code == "000000" ? "000001" : "000000"
        let credentials = CredentialsMessage(userName: "jane", password: "secret")
        for attempt in 1...4 {
            let (response, _) = try await sendCredentials(credentials, publicKey: key, code: wrong)
            XCTAssertEqual(response.status, 403, "attempt \(attempt)")
            XCTAssertEqual(response.json["error"] as? String, "wrong-code")
            XCTAssertTrue(session.expectsCredentials)
        }
        let (fifth, _) = try await sendCredentials(credentials, publicKey: key, code: wrong)
        XCTAssertEqual(fifth.status, 410)
        XCTAssertEqual(fifth.json["error"] as? String, "code-expired")
        XCTAssertFalse(session.expectsCredentials)
        // Even the right code comes too late now; the profile stays under review.
        let (right, _) = try await sendCredentials(credentials, publicKey: key, code: code)
        XCTAssertEqual(right.status, 409)
        XCTAssertEqual(right.json["error"] as? String, "sign-in-not-expected")
        XCTAssertNotNil(session.candidate)
        XCTAssertNil(session.candidate?.credentials)
    }

    func testFailedAttemptsOfTheProfileStepCountInTheCredentialsStep() async throws {
        try await start()
        let key = try XCTUnwrap(session.currentPublicKey())
        let code = try XCTUnwrap(session.invitation?.code)
        let wrong = try wrongCode()
        for attempt in 1...3 {
            let (response, _) = try await upload(Data(Profiles.good.utf8), code: wrong)
            XCTAssertEqual(response.status, 403, "attempt \(attempt)")
        }
        let (accepted, answerKey) = try await upload(Data(Profiles.userNameAndPassword.utf8))
        XCTAssertEqual(try answer(accepted, key: answerKey)["result"] as? String, "accepted")
        XCTAssertTrue(session.expectsCredentials)

        // Two more wrong codes make five for this code.
        let credentials = CredentialsMessage(userName: "jane", password: "secret")
        let (fourth, _) = try await sendCredentials(credentials, publicKey: key, code: wrong)
        XCTAssertEqual(fourth.status, 403)
        XCTAssertEqual(fourth.json["error"] as? String, "wrong-code")
        XCTAssertTrue(session.expectsCredentials)
        let (fifth, _) = try await sendCredentials(credentials, publicKey: key, code: wrong)
        XCTAssertEqual(fifth.status, 410)
        XCTAssertEqual(fifth.json["error"] as? String, "code-expired")
        XCTAssertFalse(session.expectsCredentials)
        let (right, _) = try await sendCredentials(credentials, publicKey: key, code: code)
        XCTAssertEqual(right.json["error"] as? String, "sign-in-not-expected")
        XCTAssertNil(session.candidate?.credentials)

        // That ended the round by failed attempts: the next round starts with a pause.
        session.startNewRound()
        try await assertPaused(for: .seconds(2))
    }

    func testMalformedCredentials() async throws {
        try await start()
        let (key, code, _) = try await uploadProfile(Profiles.userNameAndPassword)
        // Decrypts, but the message is cut short.
        let sealed = try TestSender.seal(publicKey: key, code: code, version: UploadProtocol.credentialsVersion,
                                         plaintext: Data([UploadProtocol.credentialsVersion, 1, 0]))
        let response = try await post(sealed.body)
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(response.json["error"] as? String, "bad-request")
        XCTAssertTrue(session.expectsCredentials)
        // A profile message in a sign-in envelope does not open either.
        let profile = try TestSender.seal(publicKey: key, code: code, version: UploadProtocol.credentialsVersion,
                                          plaintext: UploadMessage(file: Data(Profiles.good.utf8), fileName: "",
                                                                   typedName: "").encoded())
        let wrapped = try await post(profile.body)
        XCTAssertEqual(wrapped.json["error"] as? String, "bad-request")
        XCTAssertTrue(session.expectsCredentials)
    }

    func testRawBytesOfAnImportWithCredentialsHoldNoSecret() async throws {
        let recorder = ByteRecorder()
        try await start(tap: recorder.tap, code: secretTestCode)
        _ = await RawSocket.exchange(port: port, rawRequest(host: host))
        let profile = Profiles.userNameAndPasswordAndKey
        let key = try XCTUnwrap(session.currentPublicKey())
        let (response, answerKey) = try await upload(Data(profile.utf8), fileName: "secret-file-name.ovpn",
                                                     typedName: "Typed Secret Name")
        XCTAssertEqual(try answer(response, key: answerKey)["result"] as? String, "accepted")
        let credentials = CredentialsMessage(userName: "secret-user-jane", password: "secret-password-1",
                                             privateKeyPassword: "secret-key-password-2")
        let (second, secondKey) = try await sendCredentials(credentials, publicKey: key, code: secretTestCode)
        XCTAssertEqual(try answer(second, key: secondKey)["result"] as? String, "accepted")
        XCTAssertEqual(session.candidate?.credentials?.userName, "secret-user-jane")
        assertNoSecrets(in: recorder.all, profile: profile, names: ["secret-file-name", "Typed Secret Name"],
                        secrets: ["secret-user-jane", "secret-password-1", "secret-key-password-2"], code: secretTestCode)
    }
}

/// Fails if any line of `profile`, any name, any of `secrets` (user names and passwords) or
/// the code occurs in the bytes. The bundled files are taken out of the sent bytes first:
/// they are the same for everyone and contain ordinary words such as "client".
@MainActor
func assertNoSecrets(in bytes: (received: Data, sent: Data), profile: String, names: [String], secrets: [String] = [],
                     code: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(bytes.received.isEmpty, file: file, line: line)
    XCTAssertFalse(bytes.sent.isEmpty, file: file, line: line)
    var sent = bytes.sent
    if let site = try? ImportSite.load(appName: "", deviceName: "") {
        for staticFile in site.files.values {
            while let range = sent.firstRange(of: staticFile.data) { sent.removeSubrange(range) }
        }
    } else {
        XCTFail("site not loaded", file: file, line: line)
    }
    let needles = profile.split(separator: "\n").map(String.init).filter { $0.count >= 4 } + names + secrets + [code]
    for (label, data) in [("received", bytes.received), ("sent", sent)] {
        for needle in needles {
            XCTAssertNil(data.firstRange(of: Data(needle.utf8)), "\(label) bytes contain \(needle)", file: file, line: line)
        }
    }
}
