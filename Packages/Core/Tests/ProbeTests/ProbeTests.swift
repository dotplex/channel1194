import Foundation
import TestMaterial
import XCTest

@testable import Probe

final class ICMPTests: XCTestCase {
    func testChecksumOfRFC1071Example() {
        // RFC 1071, section 3: the one's complement sum of these words is 0xddf2.
        let bytes: [UInt8] = [0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]
        XCTAssertEqual(ICMP.checksum(bytes), ~UInt16(0xDDF2))
    }

    func testChecksumOfOddLength() {
        XCTAssertEqual(ICMP.checksum([0x01]), ~UInt16(0x0100))
    }

    func testIPv4EchoRequestLayout() throws {
        let source = try XCTUnwrap(IPAddress("198.51.100.2"))
        let target = try XCTUnwrap(IPAddress("198.51.100.1"))
        let packet = ICMP.echoRequest(from: source, to: target, identifier: 0x1234, sequence: 7, payload: [1, 2, 3])

        XCTAssertEqual(packet.count, 20 + 8 + 3)
        XCTAssertEqual(packet[0], 0x45)
        XCTAssertEqual(Int(packet[2]) << 8 | Int(packet[3]), packet.count)
        XCTAssertEqual(packet[9], 1)
        XCTAssertEqual(Array(packet[12..<16]), [198, 51, 100, 2])
        XCTAssertEqual(Array(packet[16..<20]), [198, 51, 100, 1])
        XCTAssertEqual(ICMP.checksum(packet[0..<20]), 0, "header checksum")
        XCTAssertEqual(packet[20], 8)
        XCTAssertEqual(Array(packet[24..<28]), [0x12, 0x34, 0x00, 0x07])
        XCTAssertEqual(ICMP.checksum(packet[20...]), 0, "ICMP checksum")
    }

    func testIPv6EchoRequestLayout() throws {
        let source = try XCTUnwrap(IPAddress("2001:db8::2"))
        let target = try XCTUnwrap(IPAddress("2001:db8::1"))
        let packet = ICMP.echoRequest(from: source, to: target, identifier: 0xBEEF, sequence: 1, payload: [9, 9])

        XCTAssertEqual(packet.count, 40 + 8 + 2)
        XCTAssertEqual(packet[0] >> 4, 6)
        XCTAssertEqual(Int(packet[4]) << 8 | Int(packet[5]), 10)
        XCTAssertEqual(packet[6], 58)
        XCTAssertEqual(Array(packet[8..<24]), source.bytes)
        XCTAssertEqual(Array(packet[24..<40]), target.bytes)
        XCTAssertEqual(packet[40], 128)
        let pseudo = Array(packet[8..<40]) + [0, 0, 0, 10, 0, 0, 0, 58]
        XCTAssertEqual(ICMP.checksum(packet[40...], partialSum: ICMP.wordSum(pseudo)), 0, "ICMPv6 checksum")
    }

    func testParsesEchoRepliesOfBothFamilies() throws {
        for (sourceText, targetText) in [("198.51.100.2", "198.51.100.1"), ("2001:db8::2", "2001:db8::1")] {
            let source = try XCTUnwrap(IPAddress(sourceText))
            let target = try XCTUnwrap(IPAddress(targetText))
            let reply = makeReply(ICMP.echoRequest(from: target, to: source, identifier: 42, sequence: 3, payload: [7]))
            XCTAssertEqual(ICMP.parseEchoReply(reply), EchoReply(source: target, identifier: 42, sequence: 3))
        }
    }

    func testRejectsRequestsAndDamagedReplies() throws {
        let source = try XCTUnwrap(IPAddress("198.51.100.2"))
        let target = try XCTUnwrap(IPAddress("198.51.100.1"))
        let request = ICMP.echoRequest(from: target, to: source, identifier: 1, sequence: 1, payload: [])
        XCTAssertNil(ICMP.parseEchoReply(request), "a request is not a reply")
        var damaged = makeReply(request)
        damaged[damaged.count - 1] ^= 0xFF
        XCTAssertNil(ICMP.parseEchoReply(damaged))
        XCTAssertNil(ICMP.parseEchoReply([]))
        XCTAssertNil(ICMP.parseEchoReply([0x45, 0, 0]))
    }

    func testAddressRoundTrip() {
        XCTAssertEqual(IPAddress("192.0.2.33")?.description, "192.0.2.33")
        XCTAssertEqual(IPAddress("2001:db8:0:0::7")?.description, "2001:db8::7")
        XCTAssertNil(IPAddress("vpn.example.com"))
    }

    /// Turns an echo request into the matching reply: type changed, checksum redone.
    private func makeReply(_ request: [UInt8]) -> [UInt8] {
        var packet = request
        if packet[0] >> 4 == 4 {
            packet[20] = ICMP.echoReplyIPv4
            packet[22] = 0
            packet[23] = 0
            let sum = ICMP.checksum(packet[20...])
            packet[22] = UInt8(sum >> 8)
            packet[23] = UInt8(sum & 0xFF)
        } else {
            packet[40] = ICMP.echoReplyIPv6
            packet[42] = 0
            packet[43] = 0
            let length = UInt32(packet.count - 40)
            let pseudo = Array(packet[8..<40])
                + [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF), 0, 0, 0, 58]
            let sum = ICMP.checksum(packet[40...], partialSum: ICMP.wordSum(pseudo))
            packet[42] = UInt8(sum >> 8)
            packet[43] = UInt8(sum & 0xFF)
        }
        return packet
    }
}

final class OptionsTests: XCTestCase {
    func testParsesAllOptions() throws {
        let options = try Options.parse(["profile.ovpn", "--ping-target", "192.0.2.1", "--ip-version", "6",
                                         "--timeout", "12", "--verbose"])
        XCTAssertEqual(options.profilePath, "profile.ovpn")
        XCTAssertTrue(options.ping)
        XCTAssertEqual(options.pingTarget, IPAddress("192.0.2.1"))
        XCTAssertEqual(options.ipVersion, 6)
        XCTAssertEqual(options.timeout, 12)
        XCTAssertTrue(options.verbose)
    }

    func testDefaults() throws {
        let options = try Options.parse(["profile.ovpn"])
        XCTAssertFalse(options.ping)
        XCTAssertEqual(options.timeout, 30)
        XCTAssertEqual(options.ipVersion, 0)
        XCTAssertNil(options.authFilePath)
        XCTAssertNil(options.keyPasswordFilePath)
        XCTAssertNil(options.compression)
        XCTAssertFalse(options.legacyCiphers)
    }

    func testParsesCredentialAndCompressionOptions() throws {
        let options = try Options.parse(["profile.ovpn", "--auth-file", "auth.txt", "--key-password-file", "key.txt",
                                         "--compression", "asym", "--legacy-ciphers"])
        XCTAssertEqual(options.authFilePath, "auth.txt")
        XCTAssertEqual(options.keyPasswordFilePath, "key.txt")
        XCTAssertEqual(options.compression, .asym)
        XCTAssertTrue(options.legacyCiphers)
        XCTAssertEqual(try Options.parse(["a.ovpn", "--compression", "no"]).compression, .no)
        XCTAssertEqual(try Options.parse(["a.ovpn", "--compression", "yes"]).compression, .yes)
    }

    func testRejectsBadInput() {
        XCTAssertThrowsError(try Options.parse([]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--ip-version", "5"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--timeout"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "b.ovpn"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--frobnicate"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--compression", "lzo"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--compression"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--auth-file"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--key-password-file"]))
        XCTAssertThrowsError(try Options.parse(["a.ovpn", "--legacy-cipher"]))
    }
}

final class CredentialsTests: XCTestCase {
    func testAuthWithTwoLines() throws {
        XCTAssertEqual(try Credentials.parseAuth("user\nsecret\n"),
                       Credentials(username: "user", password: "secret", staticChallengeResponse: nil))
        XCTAssertEqual(try Credentials.parseAuth("user\nsecret"),
                       Credentials(username: "user", password: "secret", staticChallengeResponse: nil))
    }

    func testAuthWithThreeLines() throws {
        XCTAssertEqual(try Credentials.parseAuth("user\nsecret\n123456\n"),
                       Credentials(username: "user", password: "secret", staticChallengeResponse: "123456"))
        XCTAssertEqual(try Credentials.parseAuth("user\nsecret\n\n").staticChallengeResponse, nil)
    }

    func testAuthWithCRLF() throws {
        XCTAssertEqual(try Credentials.parseAuth("user\r\nsecret\r\n123456\r\n"),
                       Credentials(username: "user", password: "secret", staticChallengeResponse: "123456"))
        XCTAssertEqual(try Credentials.parseAuth("user\r\nsecret\r"),
                       Credentials(username: "user", password: "secret", staticChallengeResponse: nil))
    }

    func testAuthKeepsSpacesInValues() throws {
        XCTAssertEqual(try Credentials.parseAuth("user\n pass word \n").password, " pass word ")
    }

    func testAuthRejectsTooFewOrTooManyLines() {
        for text in ["", "\n", "user", "user\n", "user\r\n", "\nsecret\n", "user\nsecret\n1\nextra\n"] {
            XCTAssertThrowsError(try Credentials.parseAuth(text), "\(text.debugDescription)")
        }
    }

    func testErrorsDoNotContainValues() {
        do {
            _ = try Credentials.parseAuth("hunter2\n")
            XCTFail("one line accepted")
        } catch {
            XCTAssertFalse(error.message.contains("hunter2"))
        }
    }

    func testKeyPassword() throws {
        XCTAssertEqual(try Credentials.parseKeyPassword("key secret\n"), "key secret")
        XCTAssertEqual(try Credentials.parseKeyPassword("key secret\r\nignored\n"), "key secret")
        XCTAssertThrowsError(try Credentials.parseKeyPassword(""))
        XCTAssertThrowsError(try Credentials.parseKeyPassword("\n"))
    }

    func testReadsFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let auth = directory.appendingPathComponent("auth.txt")
        try Data("user\nsecret\n".utf8).write(to: auth)
        XCTAssertEqual(try Credentials.readAuth(path: auth.path).username, "user")
        XCTAssertThrowsError(try Credentials.readAuth(path: directory.appendingPathComponent("missing").path))
        XCTAssertThrowsError(try Credentials.readKeyPassword(path: directory.appendingPathComponent("missing").path))
    }
}

final class ReportTests: XCTestCase {
    func testCertificateLine() {
        let notBefore = Date(timeIntervalSince1970: 1_735_689_600)
        let notAfter = Date(timeIntervalSince1970: 1_740_225_600)
        func line(at seconds: TimeInterval) -> String? {
            Report.certificate(notBefore: notBefore, notAfter: notAfter, now: Date(timeIntervalSince1970: seconds))
        }
        XCTAssertEqual(line(at: 1_738_000_000),
                       "client certificate: valid from 2025-01-01T00:00:00Z to 2025-02-22T12:00:00Z")
        XCTAssertEqual(line(at: 1_740_225_601),
                       "client certificate: valid from 2025-01-01T00:00:00Z to 2025-02-22T12:00:00Z, expired")
        XCTAssertEqual(line(at: 1_735_689_599),
                       "client certificate: valid from 2025-01-01T00:00:00Z to 2025-02-22T12:00:00Z, not yet valid")
        XCTAssertNil(Report.certificate(notBefore: nil, notAfter: notAfter, now: Date()))
    }

    func testUnusableDirectivesLine() {
        XCTAssertNil(Report.unusableDirectives([]))
        XCTAssertEqual(Report.unusableDirectives(["ping", "verify-hash"]), "lines the core refuses: ping, verify-hash")
    }
}

/// The built probe on synthetic profiles whose remote is a closed port on the loopback
/// address.
final class ProbeRunTests: XCTestCase {
    private func runProbe(extra: String) throws -> (status: Int32, output: String, errors: String) {
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Probe")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path), "the probe is not built")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString).ovpn")
        try Data(TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: extra).utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = executable
        process.arguments = [file.path, "--timeout", "3"]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: outputData, as: UTF8.self), String(decoding: errorData, as: UTF8.self))
    }

    func testReportsUnusableDirectivesThatTheCoreRefuses() throws {
        let run = try runProbe(extra: "log vpn.log\ntopology subnet\nverify-hash AB:CD\n")
        XCTAssertTrue(run.output.contains("\nlines the core refuses: topology, verify-hash\n"), run.output)
        XCTAssertEqual(run.status, 1)
        XCTAssertTrue(run.errors.contains("UNUSED_OPTIONS"), "the core's own failure: \(run.errors)")
        XCTAssertTrue(run.errors.contains("Ignored by option 'ignore-unknown-option': log"), "log is ignored: \(run.errors)")
    }

    func testIgnoredDirectivesGetPastTheOptions() throws {
        let run = try runProbe(extra: "log vpn.log\nstatus vpn.status\naskpass\n")
        XCTAssertFalse(run.output.contains("lines the core refuses"), run.output)
        XCTAssertFalse(run.errors.contains("UNUSED_OPTIONS"), run.errors)
    }
}
