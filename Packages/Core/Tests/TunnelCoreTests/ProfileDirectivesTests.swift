import Bridge
import TestMaterial
import XCTest

@testable import Shared
@testable import TunnelCore

final class ProfileDirectivesTests: XCTestCase {
    private func needs(_ text: String) -> SignInNeeds? {
        if case .usable(let needs) = BridgeProfileChecker.check(text) { return needs }
        return nil
    }

    private func profile(_ lines: String) -> String {
        TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: lines)
    }

    // MARK: Scan

    func testAskpassIsFoundOutsideBlocksOnly() {
        func hasAskpass(_ text: String) -> Bool { ProfileDirectives.scan(text).ignoredDirectives.contains("askpass") }
        XCTAssertTrue(hasAskpass("client\naskpass\n"))
        XCTAssertTrue(hasAskpass("client\r\n  askpass pass.txt\r\n"))
        XCTAssertTrue(hasAskpass("client\n<askpass>\nsecret\n</askpass>\n"))
        XCTAssertFalse(hasAskpass("client\n# askpass\n; askpass\n"))
        XCTAssertFalse(hasAskpass("client\n<cert>\naskpass\n</cert>\n"))
        XCTAssertFalse(hasAskpass("client\nauth-user-pass askpass\n"))
    }

    func testIgnoredDirectivesInOrderOnce() {
        let text = "client\nstatus /var/run/vpn.status 10\nlog-append /var/log/vpn.log\nASKPASS\naskpass\n"
            + "status other.status\n<connection>\nremote vpn.example.net\ndaemon\n</connection>\nwritepid vpn.pid\n"
            + "# log x\nlogfile x\n"
        XCTAssertEqual(ProfileDirectives.scan(text).ignoredDirectives, ["status", "log-append", "askpass", "writepid"],
                       "case-sensitive, inside blocks and comments not, each once")
        XCTAssertEqual(ProfileDirectives.ignoredNames,
                       ["log", "log-append", "status", "status-version", "syslog", "daemon", "writepid", "cd", "chroot",
                        "errors-to-stderr", "register-dns", "askpass"])
    }

    func testCoreText() {
        XCTAssertEqual(ProfileDirectives.coreText(for: "client\n"), "client\n", "unchanged without ignored directives")
        XCTAssertEqual(ProfileDirectives.coreText(for: "client\naskpass\n"), "client\naskpass\nignore-unknown-option askpass\n")
        XCTAssertEqual(ProfileDirectives.coreText(for: "\u{FEFF}client\naskpass"),
                       "\u{FEFF}client\naskpass\nignore-unknown-option askpass\n")
        XCTAssertEqual(ProfileDirectives.coreText(for: "client\n<cert>\naskpass\n</cert>\n"), "client\n<cert>\naskpass\n</cert>\n")
        XCTAssertEqual(ProfileDirectives.coreText(for: "daemon\nlog vpn.log\nverb 3\ndaemon\n"),
                       "daemon\nlog vpn.log\nverb 3\ndaemon\nignore-unknown-option daemon log\n")
    }

    func testUserPassAndSetenv() {
        XCTAssertTrue(ProfileDirectives.scan("auth-user-pass creds.txt\n").userPassFromFile)
        XCTAssertTrue(ProfileDirectives.scan("auth-user-pass 'my creds.txt'\n").userPassFromFile)
        XCTAssertFalse(ProfileDirectives.scan("auth-user-pass\n").userPassFromFile)
        XCTAssertFalse(ProfileDirectives.scan("auth-user-pass [inline]\n<auth-user-pass>\nu\n</auth-user-pass>\n").userPassFromFile)
        XCTAssertFalse(ProfileDirectives.scan("auth-user-pass creds.txt\nauth-user-pass\n").userPassFromFile, "the last counts")
        XCTAssertEqual(ProfileDirectives.scan("setenv USERNAME first\nsetenv USERNAME \"second one\"\n").setenvUserName,
                       "second one")
        XCTAssertNil(ProfileDirectives.scan("setenv username x\nsetenv USERNAME\n").setenvUserName)
    }

    func testNamesCBCCipher() {
        func names(_ text: String) -> Bool { ProfileDirectives.scan(text).namesCBCCipher }
        XCTAssertFalse(names("client\nremote vpn.example.net 1194 udp\n"), "no cipher line")
        XCTAssertTrue(names("cipher AES-256-CBC\n"))
        XCTAssertTrue(names("cipher aes-128-cbc\n"), "case does not matter")
        XCTAssertTrue(names("data-ciphers-fallback AES-192-CBC\n"))
        XCTAssertTrue(names("data-ciphers AES-256-GCM:AES-256-CBC\n"))
        XCTAssertTrue(names("ncp-ciphers CHACHA20-POLY1305:?Aes-128-Cbc\n"), "the ? of an optional cipher is ignored")
        XCTAssertFalse(names("cipher AES-256-GCM\n"))
        XCTAssertFalse(names("data-ciphers AES-256-GCM:CHACHA20-POLY1305\n"))
        XCTAssertFalse(names("cipher AES-256-CBC\ncipher AES-256-GCM\n"), "the last counts")
        XCTAssertTrue(names("cipher AES-256-GCM\ncipher AES-256-CBC\n"), "the last counts")
        XCTAssertTrue(names("data-ciphers AES-256-GCM\ncipher AES-256-CBC\n"), "each directive counts on its own")
        XCTAssertFalse(names("<connection>\nremote vpn.example.net\ncipher AES-256-CBC\n</connection>\n"), "not inside blocks")
        XCTAssertFalse(names("# cipher AES-256-CBC\n"))
        for other in ["BF-CBC", "DES-EDE3-CBC", "CAMELLIA-256-CBC", "AES-256-CBC-HMAC", "?AES-256-CBC"] {
            XCTAssertFalse(names("cipher \(other)\n"), other)
        }
        XCTAssertFalse(names("data-ciphers BF-CBC:DES-EDE3-CBC\n"))
    }

    // MARK: Needs from the real evaluation

    func testCertificateProfileNeedsNothing() {
        XCTAssertEqual(needs(profile("")), .nothing)
    }

    func testEncryptedKeyNeedsItsPassword() {
        XCTAssertEqual(needs(TestKeyMaterial.profile(key: TestKeyMaterial.encryptedPKCS8Key)), SignInNeeds(privateKeyPassword: true))
        XCTAssertEqual(needs(TestKeyMaterial.profile(key: TestKeyMaterial.encryptedTraditionalKey, extra: "askpass\n")),
                       SignInNeeds(privateKeyPassword: true))
    }

    func testUserNameAndPassword() {
        XCTAssertEqual(needs(profile("auth-user-pass\n")), SignInNeeds(userNameAndPassword: true))
        XCTAssertEqual(needs(profile("auth-user-pass\nstatic-challenge \"Enter PIN\" 1\n")),
                       SignInNeeds(userNameAndPassword: true, staticChallenge: true))
        XCTAssertEqual(needs(profile("static-challenge \"Enter PIN\" 1\n")), .nothing, "no challenge without a password")
    }

    func testLockedUserName() {
        XCTAssertEqual(needs(profile("auth-user-pass\nsetenv USERNAME fixed\n")),
                       SignInNeeds(userNameAndPassword: true, lockedUserName: "fixed"))
        XCTAssertEqual(needs(profile("<auth-user-pass>\nfixed\n</auth-user-pass>\n")),
                       SignInNeeds(userNameAndPassword: true, lockedUserName: "fixed"))
        // The core takes the file name for a user name; the session does not.
        XCTAssertEqual(needs(profile("auth-user-pass creds.txt\n")), SignInNeeds(userNameAndPassword: true))
        XCTAssertEqual(needs(profile("setenv USERNAME fixed\nauth-user-pass creds.txt\n")),
                       SignInNeeds(userNameAndPassword: true, lockedUserName: "fixed"))
    }

    func testEmbeddedCredentialsNeedNothing() {
        XCTAssertEqual(needs(profile("<auth-user-pass>\nuser\npassword\n</auth-user-pass>\n")), .nothing)
    }

    func testInvalidProfiles() {
        XCTAssertEqual(BridgeProfileChecker.check("client\nremote vpn.example.net 1194 udp\n"),
                       .invalid("no client certificate and key in the profile"))
        if case .invalid = BridgeProfileChecker.check("client\n<ca>\n") {} else { XCTFail("an unclosed block is invalid") }
    }
}
