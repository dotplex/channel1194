// The core's verdict on directives it does not use, through the real evaluation, and the
// real client's connect for comparison. Without a server: the profiles' remote is a closed
// port on the loopback address, and a connect that gets past the options is stopped.

import Bridge
import Foundation
import TestMaterial
import XCTest

@testable import Shared
@testable import TunnelCore

final class UnusableDirectivesTests: XCTestCase {
    private func profile(_ extra: String, key: String = TestKeyMaterial.plainKey) -> String {
        TestKeyMaterial.profile(key: key, extra: extra)
    }

    /// The evaluation's verdict on `text` as it is.
    private func verdict(_ text: String) -> [String] {
        let evaluation = ProfileEvaluation.evaluate(profile: text)
        XCTAssertFalse(evaluation.isError, evaluation.message)
        return evaluation.unusableDirectives
    }

    /// The verdict on the text a session hands the core.
    private func coreVerdict(_ text: String) -> [String] {
        verdict(ProfileDirectives.coreText(for: text))
    }

    // MARK: Connect

    private enum ConnectOutcome: Equatable {
        /// The connect ended on the check of unused options, with the core's message.
        case refused(String)
        /// The connect got past the options and went on to the server.
        case wentOn
        case other(String)
    }

    private final class Recorder: SessionClientDelegate {
        let signal = DispatchSemaphore(value: 0)
        var end: SessionEnd?
        var sawEvent = false

        func sessionClient(didReceive event: CoreEvent) {
            if !sawEvent {
                sawEvent = true
                signal.signal()
            }
        }
        func sessionClient(establishWith configuration: TunnelNetworkConfiguration,
                           completion: @escaping @Sendable (Bool) -> Void) { completion(false) }
        func sessionClient(didReceivePackets packets: [Data], protocols: [NSNumber]) {}
        func sessionClient(didLog message: String) {}
        func sessionClient(didTearDownDisconnecting disconnecting: Bool) {}
        func sessionClient(didFinishWith end: SessionEnd) {
            self.end = end
            signal.signal()
        }
    }

    /// Connects the real client with `text` and reports how far it got.
    private func connect(_ text: String) -> ConnectOutcome {
        let queue = DispatchQueue(label: "unusable.client")
        let recorder = Recorder()
        let client = BridgeSessionClient.factory(TunnelConfiguration(profile: text), recorder, queue)
        client.connect()
        _ = recorder.signal.wait(timeout: .now() + 10)
        var end = queue.sync { recorder.end }
        if end == nil {
            client.stop()
            while queue.sync(execute: { recorder.end }) == nil, recorder.signal.wait(timeout: .now() + 10) == .success {}
            end = queue.sync { recorder.end }
            return queue.sync { recorder.sawEvent } ? .wentOn : .other("no end")
        }
        guard let end else { return .other("no end") }
        if end.label == "UNUSED_OPTIONS_ERROR" { return .refused(end.message) }
        return queue.sync { recorder.sawEvent } && !end.isError ? .wentOn : .other("\(end.label): \(end.message)")
    }

    // MARK: Verdict

    func testCleanProfileReportsNothing() {
        XCTAssertEqual(verdict(profile("")), [])
        XCTAssertEqual(verdict(profile("persist-key\npersist-tun\nverb 3\nresolv-retry infinite\nnobind\n")), [],
                       "options the core ignores with or without a warning")
    }

    func testEachIgnoredDirectiveIsMadeHarmless() {
        let lines = [
            "log /var/log/vpn.log", "log-append /var/log/vpn.log", "status /var/run/vpn.status 10", "status-version 2",
            "syslog vpn", "daemon vpn", "writepid /var/run/vpn.pid", "cd /etc/openvpn", "chroot /var/empty",
            "errors-to-stderr", "register-dns", "askpass key-password.txt",
        ]
        XCTAssertEqual(Set(lines.map { String($0.prefix { $0 != " " }) }), ProfileDirectives.ignoredNames)
        for line in lines {
            let name = String(line.prefix { $0 != " " })
            let text = profile(line + "\n")
            XCTAssertEqual(verdict(text), [name], "\(line): the core refuses it as it is")
            XCTAssertEqual(coreVerdict(text), [], "\(line): ignored in the text for the core")
        }
        let all = profile(lines.joined(separator: "\n") + "\n")
        XCTAssertEqual(verdict(all), lines.map { String($0.prefix { $0 != " " }) })
        XCTAssertEqual(coreVerdict(all), [])
        XCTAssertEqual(connect(ProfileDirectives.coreText(for: all)), .wentOn, "the real connect gets past them")
        guard case .refused = connect(all) else { return XCTFail("the real connect ends on them as they are") }
    }

    func testDirectivesThatAreNeverIgnored() {
        let lines = [
            "verify-hash 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33", "capath /etc/ssl/certs",
            "x509-username-field emailAddress", "socks-proxy 192.0.2.1 1080", "client-nat snat 192.0.2.0 255.255.255.0 198.51.100.0",
            "single-session", "tls-server",
        ]
        for line in lines {
            let name = String(line.prefix { $0 != " " })
            XCTAssertFalse(ProfileDirectives.ignoredNames.contains(name), name)
            let text = profile(line + "\n")
            XCTAssertEqual(ProfileDirectives.coreText(for: text), text, "\(name): the text for the core is unchanged")
            XCTAssertEqual(coreVerdict(text), [name], name)
        }
    }

    func testNamesInOrderOnceWithoutArguments() {
        let text = profile("topology subnet-secret-argument\nverify-hash AB:CD:SECRET-ARGUMENT\nlog vpn.log\n"
            + "topology net30\nifconfig 10.8.0.2 255.255.255.0\nverify-hash EF:01\nmanagement 127.0.0.1 7505\n")
        let names = coreVerdict(text)
        XCTAssertEqual(names, ["topology", "verify-hash", "ifconfig", "management"])
        XCTAssertFalse(names.joined().contains("SECRET"))
        XCTAssertFalse(names.joined().contains("secret"))
    }

    func testProfilesThatPassAsBefore() {
        let cases: [(String, String)] = [
            ("key password", profile("", key: TestKeyMaterial.encryptedPKCS8Key)),
            ("traditional key password", profile("askpass\n", key: TestKeyMaterial.encryptedTraditionalKey)),
            ("user name and password", profile("auth-user-pass\n")),
            ("static challenge", profile("auth-user-pass\nstatic-challenge \"Enter PIN\" 1\n")),
            ("embedded credentials", profile("<auth-user-pass>\nuser\npassword\n</auth-user-pass>\n")),
            ("compression", profile("compress lz4-v2\n")),
            ("old compression", profile("comp-lzo\n")),
            ("CBC cipher", profile("cipher AES-256-CBC\nauth SHA256\n")),
            ("CBC in data-ciphers", profile("data-ciphers AES-256-GCM:AES-128-CBC\ndata-ciphers-fallback AES-128-CBC\n")),
            ("several remotes", profile("remote 127.0.0.1 10 udp\nremote 127.0.0.1 11 tcp\nremote-random\n")),
            ("connection blocks", profile("<connection>\nremote 127.0.0.1 12 udp\n</connection>\n")),
            ("setenv opt", profile("setenv opt block-outside-dns\nsetenv opt frobnicate-widgets 3\n")),
            ("access server meta", profile("# OVPN_ACCESS_SERVER_NO_WEB=true\n")),
        ]
        for (name, text) in cases {
            XCTAssertEqual(coreVerdict(text), [], name)
        }
        // Without a client certificate: user name and password only.
        let noCertificate = "client\ndev tun\nremote 127.0.0.1 9 tcp\nsetenv CLIENT_CERT 0\nauth-user-pass\n"
            + "<ca>\n\(TestKeyMaterial.certificate)\n</ca>\n"
        XCTAssertEqual(coreVerdict(noCertificate), [])
    }

    func testEncryptedKeyStillGetsAVerdict() {
        for key in [TestKeyMaterial.encryptedPKCS8Key, TestKeyMaterial.encryptedTraditionalKey] {
            XCTAssertEqual(coreVerdict(profile("topology subnet\n", key: key)), ["topology"])
            XCTAssertEqual(coreVerdict(profile("<extra-certs>\n\(TestKeyMaterial.certificate)\n</extra-certs>\n", key: key)),
                           [], "the certificate directives count as used")
        }
    }

    func testUnreadableAndExternalProfilesReportNothing() {
        let external = ProfileEvaluation.evaluate(profile: "client\nremote 127.0.0.1 9 tcp\ntopology subnet\n")
        XCTAssertTrue(external.externalPKI)
        XCTAssertEqual(external.unusableDirectives, [])
        let broken = ProfileEvaluation.evaluate(profile: "client\ntopology subnet\n<ca>\n")
        XCTAssertTrue(broken.isError)
        XCTAssertEqual(broken.unusableDirectives, [])
        // A build that fails before the check (here at the certificate) gives no verdict.
        let placeholder = "client\nremote 127.0.0.1 9 tcp\ntopology subnet\n<cert>\nplaceholder\n</cert>\n<key>\nplaceholder\n</key>\n"
        XCTAssertEqual(ProfileEvaluation.evaluate(profile: placeholder).unusableDirectives, [])
    }

    func testTiming() {
        let clean = profile("")
        let refused = profile("topology subnet\nverify-hash AB\nmanagement 127.0.0.1 7505\n")
        _ = ProfileEvaluation.evaluate(profile: clean)
        let rounds = 20
        var start = Date()
        for _ in 0..<rounds { _ = ProfileEvaluation.evaluate(profile: clean) }
        let cleanMS = Date().timeIntervalSince(start) * 1000 / Double(rounds)
        start = Date()
        for _ in 0..<rounds { _ = ProfileEvaluation.evaluate(profile: refused) }
        let refusedMS = Date().timeIntervalSince(start) * 1000 / Double(rounds)
        print(String(format: "Profile evaluation: %.1f ms for a clean profile, %.1f ms with three refused directives",
                     cleanMS, refusedMS))
        XCTAssertLessThan(cleanMS, 250)
        XCTAssertLessThan(refusedMS, 500)
    }

    // MARK: Lines common in client profiles

    /// For lines that client profiles written for OpenVPN 2 often carry, the verdict says
    /// what the real connect does: refused exactly when the connect ends on the line. The
    /// lines the core refuses are listed, so that a new version of the core shows a change.
    func testCommonLinesGetTheVerdictOfAConnect() {
        let lines = [
            "nobind", "persist-key", "persist-tun", "resolv-retry infinite", "verb 3", "mute 20", "mute-replay-warnings",
            "remote-cert-tls server", "auth-nocache", "auth-retry interact", "script-security 2", "float", "fast-io",
            "sndbuf 0", "rcvbuf 0", "tun-mtu 1500", "mssfix 1400", "reneg-sec 0", "key-direction 1", "comp-lzo no",
            "compress", "redirect-gateway def1", "route 192.0.2.0 255.255.255.0", "route-nopull", "route-delay 2",
            "route-method exe", "dhcp-option DNS 192.0.2.53", "block-outside-dns", "register-dns",
            "pull-filter ignore redirect-gateway", "tls-cipher TLS-ECDHE-ECDSA-WITH-AES-256-GCM-SHA384",
            "tls-version-min 1.2", "auth SHA256", "cipher AES-256-GCM", "data-ciphers AES-256-GCM:CHACHA20-POLY1305",
            "user nobody", "group nogroup", "keepalive 10 60", "ping 10", "ping-restart 60", "ping-exit 120",
            "explicit-exit-notify 1", "server-poll-timeout 4", "connect-retry 5", "connect-timeout 10", "hand-window 30",
            "tran-window 3600", "inactive 3600", "push-peer-info", "allow-compression no", "tun-ipv6", "lport 0",
            "up /etc/openvpn/up.sh", "down /etc/openvpn/down.sh", "ns-cert-type server", "verify-x509-name server name",
        ]
        var refused: [String] = []
        for line in lines {
            let name = String(line.prefix { $0 != " " })
            let text = profile(line + "\n")
            let names = coreVerdict(text)
            switch connect(ProfileDirectives.coreText(for: text)) {
            case .wentOn: XCTAssertEqual(names, [], "\(line): the connect goes on")
            case .refused: XCTAssertEqual(names, [name], "\(line): the connect ends on it")
            case .other(let message): XCTFail("\(line): \(message)")
            }
            if !names.isEmpty { refused.append(name) }
        }
        XCTAssertEqual(refused, ["ping-exit"])
    }

    // MARK: Findings

    /// What the core does with directives its lists class as fatal, in a client profile: the
    /// verdict, the real connect, and whether `ignore-unknown-option` overrides it.
    func testFindings() {
        struct Finding {
            var line: String
            var name: String
            /// The category in the core's message, nil when the connect goes on.
            var category: String?
            var ignorable: Bool
        }
        let pushOnly = "Option allowed only to be pushed by the server"
        let removed = "Removed deprecated option"
        let management = "OpenVPN management interface is not supported by this client"
        let unknown = "UNKNOWN/UNSUPPORTED OPTIONS"
        let findings = [
            Finding(line: "ping 10", name: "ping", category: nil, ignorable: true),
            Finding(line: "ping-restart 60", name: "ping-restart", category: nil, ignorable: true),
            Finding(line: "topology subnet", name: "topology", category: pushOnly, ignorable: false),
            Finding(line: "ifconfig 10.8.0.2 255.255.255.0", name: "ifconfig", category: pushOnly, ignorable: false),
            Finding(line: "ncp-disable", name: "ncp-disable", category: removed, ignorable: false),
            Finding(line: "no-replay", name: "no-replay", category: removed, ignorable: false),
            Finding(line: "no-iv", name: "no-iv", category: removed, ignorable: false),
            Finding(line: "management 127.0.0.1 7505", name: "management", category: management, ignorable: true),
            Finding(line: "management-query-passwords", name: "management-query-passwords", category: management,
                    ignorable: true),
            Finding(line: "auth-user-pass-verify /bin/check via-env", name: "auth-user-pass-verify",
                    category: "Server only option", ignorable: false),
            Finding(line: "frobnicate-widgets 3", name: "frobnicate-widgets", category: unknown, ignorable: true),
            Finding(line: "setenv opt frobnicate-widgets 3", name: "frobnicate-widgets", category: nil, ignorable: true),
            Finding(line: "setenv opt topology subnet", name: "topology", category: pushOnly, ignorable: false),
            Finding(line: "persist-key\npersist-key", name: "persist-key", category: nil, ignorable: true),
            Finding(line: "tls-version-min 1.2\ntls-version-min 1.2", name: "tls-version-min", category: nil, ignorable: true),
            Finding(line: "log vpn.log", name: "log", category: unknown, ignorable: true),
            Finding(line: "verify-hash AB:CD", name: "verify-hash", category: unknown, ignorable: true),
        ]
        for finding in findings {
            let text = profile(finding.line + "\n")
            let ignored = profile(finding.line + "\nignore-unknown-option \(finding.name)\n")
            if let category = finding.category {
                XCTAssertEqual(verdict(text), [finding.name], finding.line)
                XCTAssertEqual(connect(text), .refused("\(category): \(finding.name)\n"), finding.line)
            } else {
                XCTAssertEqual(verdict(text), [], finding.line)
                XCTAssertEqual(connect(text), .wentOn, finding.line)
            }
            if finding.ignorable {
                XCTAssertEqual(verdict(ignored), [], "\(finding.line) with ignore-unknown-option")
            } else {
                XCTAssertEqual(verdict(ignored), [finding.name], "\(finding.line) with ignore-unknown-option")
                XCTAssertEqual(connect(ignored), .refused("\(finding.category ?? ""): \(finding.name)\n"),
                               "\(finding.line) with ignore-unknown-option")
            }
        }
    }
}
