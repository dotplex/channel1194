import Foundation
import XCTest

@testable import AppCore
import Shared
import TestMaterial

/// Synthetic profiles. The core's reading accepts placeholder text in the certificate and
/// key blocks; nothing here is a real key.
private enum Profiles {
    static let fingerprint = "peer-fingerprint 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
        + "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"

    static func make(remote: String? = "remote vpn.example.net 1194", _ extra: [String] = [],
                     certificate: Bool = true) -> String {
        var lines = ["client", "dev tun", "proto udp"]
        if let remote { lines.append(remote) }
        lines += ["nobind", fingerprint]
        lines += extra
        if certificate { lines += ["<cert>", "placeholder", "</cert>", "<key>", "placeholder", "</key>"] }
        return lines.joined(separator: "\n") + "\n"
    }

    static let good = make()

    /// A profile whose client certificate is `certificate`, with a placeholder key.
    static func with(certificate: String, _ extra: [String] = []) -> String {
        make(extra + ["<cert>", certificate, "</cert>", "<key>", "placeholder", "</key>"], certificate: false)
    }

    /// A certificate and a key block that the core takes as encrypted.
    static let encryptedKey = ["<cert>", "placeholder", "</cert>", "<key>",
                               "-----BEGIN ENCRYPTED PRIVATE KEY-----", "AAAA",
                               "-----END ENCRYPTED PRIVATE KEY-----", "</key>"]
}

final class ProfileCheckTests: XCTestCase {
    private func check(_ text: String, fileName: String? = nil, typedName: String? = nil)
        -> Result<ProfileCandidate, ProfileRefusal> {
        ProfileCheck.check(Data(text.utf8), fileName: fileName, typedName: typedName)
    }

    private func refusal(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> ProfileRefusal? {
        switch check(text) {
        case .success(let candidate):
            XCTFail("accepted: \(candidate)", file: file, line: line)
            return nil
        case .failure(let refusal):
            return refusal
        }
    }

    // MARK: Accepted

    func testGoodProfile() throws {
        let candidate = try check(Profiles.good, fileName: "Home.ovpn").get()
        XCTAssertEqual(candidate.name, "Home")
        XCTAssertEqual(candidate.serverHost, "vpn.example.net")
        XCTAssertEqual(candidate.serverPort, 1194)
        XCTAssertEqual(candidate.transportProtocol, "UDP")
        XCTAssertEqual(candidate.signIn, .certificate)
        XCTAssertEqual(candidate.text, Profiles.good)
        XCTAssertNil(candidate.credentials)
    }

    func testTCPAndPort() throws {
        let candidate = try check(Profiles.make(remote: "remote vpn.example.net 443 tcp")).get()
        XCTAssertEqual(candidate.serverPort, 443)
        XCTAssertEqual(candidate.transportProtocol, "TCP")
    }

    func testByteOrderMarkIsDropped() throws {
        let candidate = try ProfileCheck.check(Data([0xEF, 0xBB, 0xBF]) + Data(Profiles.good.utf8)).get()
        XCTAssertEqual(candidate.text, Profiles.good)
    }

    func testInlineMarkerIsNoFile() throws {
        let text = Profiles.make(["tls-crypt [inline]", "<tls-crypt>", "placeholder", "</tls-crypt>"])
        if case .failure(.refersToFiles(let files)) = check(text) { XCTFail("files: \(files)") }
    }

    // MARK: Sign-in

    private func requirements(_ text: String, file: StaticString = #filePath, line: UInt = #line)
        -> SignInRequirements? {
        switch check(text) {
        case .success(let candidate):
            return candidate.signIn
        case .failure(let refusal):
            XCTFail("refused: \(refusal)", file: file, line: line)
            return nil
        }
    }

    func testCertificateOnly() {
        let signIn = requirements(Profiles.good)
        XCTAssertEqual(signIn, .certificate)
        XCTAssertEqual(signIn?.asksForAnything, false)
        XCTAssertEqual(signIn?.needsInputAtEveryConnect, false)
    }

    func testCertificateWithUserNameAndPassword() {
        let signIn = requirements(Profiles.make(["auth-user-pass"]))
        XCTAssertEqual(signIn, SignInRequirements(clientCertificate: true, userNameAndPassword: true))
        XCTAssertEqual(signIn?.asksForAnything, true)
        XCTAssertEqual(signIn?.canSavePasswords, true)
        XCTAssertEqual(signIn?.needsInputAtEveryConnect, false)
    }

    func testUserNameAndPasswordWithoutCertificate() {
        let signIn = requirements(Profiles.make(["auth-user-pass", "setenv CLIENT_CERT 0"], certificate: false))
        XCTAssertEqual(signIn, SignInRequirements(userNameAndPassword: true))
        // The alternative the core also takes.
        XCTAssertEqual(requirements(Profiles.make(["auth-user-pass", "client-cert-not-required"], certificate: false)),
                       SignInRequirements(userNameAndPassword: true))
    }

    func testStaticChallenge() {
        let shown = requirements(Profiles.make(["auth-user-pass", "static-challenge \"Enter your PIN\" 1"]))
        XCTAssertEqual(shown, SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                                 staticChallenge: StaticChallenge(text: "Enter your PIN", echo: true)))
        XCTAssertEqual(shown?.needsInputAtEveryConnect, true)
        let hidden = requirements(Profiles.make(["auth-user-pass", "static-challenge 'One-time code' 0"]))
        XCTAssertEqual(hidden, SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                                  staticChallenge: StaticChallenge(text: "One-time code", echo: false)))
        // Without a user name and password the core ignores a static challenge.
        XCTAssertEqual(requirements(Profiles.make(["static-challenge \"Enter your PIN\" 1"])), .certificate)
    }

    func testEncryptedPrivateKey() {
        let signIn = requirements(Profiles.make(Profiles.encryptedKey, certificate: false))
        XCTAssertEqual(signIn, SignInRequirements(clientCertificate: true, privateKeyPassword: true))
        XCTAssertEqual(signIn?.asksForAnything, true)
        XCTAssertEqual(signIn?.canSavePasswords, true)
        XCTAssertEqual(signIn?.needsInputAtEveryConnect, false)
    }

    func testPasswordSaveNotAllowed() {
        let signIn = requirements(Profiles.make(["auth-user-pass", "setenv ALLOW_PASSWORD_SAVE 0"]))
        XCTAssertEqual(signIn, SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                                  allowsPasswordSave: false))
        XCTAssertEqual(signIn?.canSavePasswords, false)
        XCTAssertEqual(signIn?.needsInputAtEveryConnect, true)
        // For a key password alone the core reports nothing; the profile's setting counts.
        XCTAssertEqual(requirements(Profiles.make(Profiles.encryptedKey + ["setenv ALLOW_PASSWORD_SAVE 0"],
                                                  certificate: false)),
                       SignInRequirements(clientCertificate: true, privateKeyPassword: true, allowsPasswordSave: false))
        XCTAssertEqual(requirements(Profiles.make(Profiles.encryptedKey + ["allow-password-save 0"],
                                                  certificate: false))?.allowsPasswordSave, false)
    }

    func testLockedUserName() {
        let expected = SignInRequirements(clientCertificate: true, userNameAndPassword: true, lockedUserName: "alice")
        XCTAssertEqual(requirements(Profiles.make(["setenv USERNAME alice", "auth-user-pass"])), expected)
        XCTAssertEqual(requirements(Profiles.make(["<auth-user-pass>", "alice", "</auth-user-pass>"])), expected)
    }

    func testEmbeddedUserNameAndPassword() {
        let signIn = requirements(Profiles.make(["<auth-user-pass>", "alice", "secret", "</auth-user-pass>"]))
        XCTAssertEqual(signIn, SignInRequirements(clientCertificate: true, embeddedCredentials: true))
        XCTAssertEqual(signIn?.asksForAnything, false)
    }

    func testUserNameAndPasswordFromAFile() {
        // Credentials in a file are credentials, not a missing file; the app asks for them.
        let signIn = requirements(Profiles.make(["auth-user-pass login.txt"]))
        XCTAssertEqual(signIn, SignInRequirements(clientCertificate: true, userNameAndPassword: true))
        // The core would take the file name for a locked user name; only setenv locks it.
        XCTAssertEqual(requirements(Profiles.make(["setenv USERNAME bob", "auth-user-pass login.txt"]))?.lockedUserName,
                       "bob")
    }

    func testAskpass() {
        // Whether a key password is needed is the core's reading of the key, not askpass.
        XCTAssertEqual(requirements(Profiles.make(["askpass"])), .certificate)
        XCTAssertEqual(requirements(Profiles.make(["askpass key-password.txt"])), .certificate)
        XCTAssertEqual(requirements(Profiles.make(Profiles.encryptedKey + ["askpass key-password.txt"],
                                                  certificate: false)),
                       SignInRequirements(clientCertificate: true, privateKeyPassword: true))
    }

    // MARK: Directives the core does not use

    /// A profile with a real certificate and key, so that the core can build its client
    /// options; the check of unused directives needs that.
    private func real(_ extra: [String], key: String = TestKeyMaterial.plainKey) -> String {
        TestKeyMaterial.profile(key: key, extra: extra.map { $0 + "\n" }.joined())
    }

    func testUnusableDirectivesAreRefusedByName() {
        XCTAssertEqual(refusal(real(["topology subnet", "verify-hash AB:CD:EF", "topology net30", "ifconfig 10.8.0.2 255.255.255.0"])),
                       .unusableDirectives(["topology", "verify-hash", "ifconfig"]))
        for line in ["verify-hash AB:CD", "capath /etc/ssl/certs", "x509-username-field emailAddress", "socks-proxy 192.0.2.1",
                     "client-nat snat 192.0.2.0 255.255.255.0 198.51.100.0", "single-session", "tls-server"] {
            let name = String(line.prefix { $0 != " " })
            XCTAssertEqual(refusal(real([line])), .unusableDirectives([name]), line)
        }
    }

    func testIgnoredDirectivesAreAcceptedAndKept() throws {
        let lines = ["log /var/log/vpn.log", "log-append vpn.log", "status vpn.status 10", "status-version 2", "syslog",
                     "daemon", "writepid vpn.pid", "cd /etc/openvpn", "chroot /var/empty", "errors-to-stderr", "register-dns", "askpass"]
        for line in lines {
            let text = real([line])
            XCTAssertEqual(try check(text).get().text, text, line)
        }
        let all = real(lines)
        let candidate = try check(all).get()
        XCTAssertEqual(candidate.text, all, "stored as uploaded")
        XCTAssertEqual(candidate.signIn, .certificate)
        XCTAssertEqual(refusal(real(lines + ["management 127.0.0.1 7505"])), .unusableDirectives(["management"]))
    }

    func testPasswordProfilesStillPass() throws {
        XCTAssertEqual(try check(real([], key: TestKeyMaterial.encryptedPKCS8Key)).get().signIn.privateKeyPassword, true)
        XCTAssertEqual(try check(real(["askpass key-password.txt"], key: TestKeyMaterial.encryptedTraditionalKey)).get()
            .signIn.privateKeyPassword, true)
        XCTAssertEqual(try check(real(["auth-user-pass", "static-challenge \"PIN\" 1"])).get().signIn.userNameAndPassword, true)
        XCTAssertEqual(refusal(real(["topology subnet"], key: TestKeyMaterial.encryptedPKCS8Key)),
                       .unusableDirectives(["topology"]), "found with a key that needs a password, too")
    }

    func testOrderOfRefusals() {
        // Separate files, an unreadable profile and external PKI come first.
        XCTAssertEqual(refusal(real(["topology subnet", "tls-auth ta.key 1"])), .refersToFiles(["ta.key"]))
        if case .unreadable = refusal(real(["topology subnet", "<tls-auth>"])) {} else { XCTFail("unreadable first") }
        XCTAssertEqual(refusal("client\nremote vpn.example.net 1194\ntopology subnet\n"), .needsExternalCertificate)
    }

    // MARK: Refused

    func testNotText() {
        XCTAssertEqual(ProfileCheck.check(Data([0xC3, 0x28, 0x41])), .failure(.notText))
        XCTAssertEqual(ProfileCheck.check(Data("client\0remote".utf8)), .failure(.notText))
    }

    func testEmpty() {
        XCTAssertEqual(ProfileCheck.check(Data()), .failure(.empty))
        XCTAssertEqual(check(" \n\t\r\n"), .failure(.empty))
    }

    func testTooLarge() {
        let data = Data(repeating: UInt8(ascii: "#"), count: ProfileCheck.maximumSize + 1)
        XCTAssertEqual(ProfileCheck.check(data), .failure(.tooLarge(limit: ProfileCheck.maximumSize)))
        let exact = Data(repeating: UInt8(ascii: " "), count: ProfileCheck.maximumSize)
        XCTAssertEqual(ProfileCheck.check(exact), .failure(.empty))
    }

    func testFileReferencesInOrder() {
        let text = Profiles.make(["ca ca.crt", "cert client.crt", "key client.key", "tls-auth ta.key 1", "ca ca.crt"],
                                 certificate: false)
        XCTAssertEqual(refusal(text), .refersToFiles(["ca.crt", "client.crt", "client.key", "ta.key"]))
    }

    func testExternalPKI() {
        XCTAssertEqual(refusal(Profiles.make(certificate: false)), .needsExternalCertificate)
    }

    func testNoServer() {
        guard case .unreadable(let message)? = refusal(Profiles.make(remote: nil)) else { return XCTFail("not unreadable") }
        XCTAssertTrue(message.contains("remote"), message)
    }

    func testUnreadable() {
        guard case .unreadable(let message)? = refusal("client\nremote vpn.example.net 1194\n<ca>\nunterminated\n") else {
            return XCTFail("not unreadable")
        }
        XCTAssertFalse(message.isEmpty)
    }

    // MARK: Certificate dates

    /// A moment in 2026, when the test certificates are expired, valid and not valid yet.
    private let now2026 = ISO8601DateFormatter().date(from: "2026-11-24T12:00:00Z")!

    func testExpiredCertificateIsRefusedWithItsDate() {
        let text = Profiles.with(certificate: TestCertificates.expired)
        XCTAssertEqual(ProfileCheck.check(Data(text.utf8), now: now2026),
                       .failure(.certificateExpired(expiry: TestCertificates.expiredDates.notAfter)))
        // The last moment of the period still counts as valid.
        let atExpiry = ProfileCheck.check(Data(text.utf8), now: TestCertificates.expiredDates.notAfter)
        XCTAssertEqual(try atExpiry.get().certificateValidity, TestCertificates.expiredDates)
    }

    func testValidAndNotYetValidCertificatesAreAcceptedWithTheirDates() throws {
        let valid = try ProfileCheck.check(Data(Profiles.with(certificate: TestCertificates.valid).utf8), now: now2026).get()
        XCTAssertEqual(valid.certificateValidity, TestCertificates.validDates)
        XCTAssertEqual(valid.signIn, .certificate)

        // Not valid yet, however far ahead: the import takes it, and the dates are kept.
        let future = try ProfileCheck.check(Data(Profiles.with(certificate: TestCertificates.notYetValid).utf8),
                                            now: now2026).get()
        XCTAssertEqual(future.certificateValidity, TestCertificates.notYetValidDates)
    }

    func testUnknownDatesAreAccepted() throws {
        // A placeholder certificate, and no certificate at all.
        XCTAssertNil(try ProfileCheck.check(Data(Profiles.good.utf8), now: now2026).get().certificateValidity)
        let noCertificate = Profiles.make(["auth-user-pass", "setenv CLIENT_CERT 0"], certificate: false)
        XCTAssertNil(try ProfileCheck.check(Data(noCertificate.utf8), now: now2026).get().certificateValidity)
        // A certificate the profile turns off is not checked.
        let turnedOff = Profiles.with(certificate: TestCertificates.expired, ["auth-user-pass", "setenv CLIENT_CERT 0"])
        let candidate = try ProfileCheck.check(Data(turnedOff.utf8), now: now2026).get()
        XCTAssertNil(candidate.certificateValidity)
        XCTAssertFalse(candidate.signIn.clientCertificate)
    }

    func testUnusableDirectivesBeforeExpiredCertificate() {
        // The expired certificate with its matching key, so that the core can build its
        // client options and find the unusable line.
        let expiry = ISO8601DateFormatter().date(from: "2025-02-22T12:00:00Z")!
        func profile(_ extra: String) -> String {
            TestKeyMaterial.profile(key: TestKeyMaterial.plainKey, extra: extra,
                                    certificate: TestKeyMaterial.expiredCertificate)
        }
        XCTAssertEqual(ProfileCheck.check(Data(profile("topology subnet\n").utf8), now: now2026),
                       .failure(.unusableDirectives(["topology"])))
        XCTAssertEqual(ProfileCheck.check(Data(profile("").utf8), now: now2026),
                       .failure(.certificateExpired(expiry: expiry)))
    }

    func testOrderOfChecks() {
        // Files come before the core's reading, the core's reading before external PKI.
        let text = Profiles.make(["auth-user-pass", "ca ca.crt", "<ca>"], certificate: false)
        XCTAssertEqual(refusal(text), .refersToFiles(["ca.crt"]))
        guard case .unreadable? = refusal(Profiles.make(["<ca>"], certificate: false)) else {
            return XCTFail("not unreadable")
        }
    }

    // MARK: Names

    func testNamePriority() throws {
        let named = Profiles.make(["setenv FRIENDLY_NAME \"Office Network\""])
        XCTAssertEqual(try check(named, fileName: "file.ovpn", typedName: "  My \n VPN ").get().name, "My VPN")
        XCTAssertEqual(try check(named, fileName: "file.ovpn", typedName: " \t").get().name, "Office Network")
        // Without a name of its own the core reports the server host, which comes last.
        XCTAssertEqual(try check(Profiles.good, fileName: "folder/work-vpn.conf").get().name, "work-vpn")
        XCTAssertEqual(try check(Profiles.good).get().name, "vpn.example.net")
    }

    func testSanitizedName() {
        XCTAssertEqual(ProfileCheck.sanitizedName("A\u{0007}B\u{202E}C"), "ABC")
        XCTAssertEqual(ProfileCheck.sanitizedName("  Tab\there  "), "Tab here")
        XCTAssertEqual(ProfileCheck.sanitizedName("👩‍💻 Desk"), "👩‍💻 Desk")
        let long = ProfileCheck.sanitizedName(String(repeating: "x", count: 200))
        XCTAssertEqual(long.count, ProfileCheck.maximumNameLength)
        XCTAssertEqual(ProfileCheck.displayName(typed: "\u{0001}", profileNames: [], fileName: ".ovpn",
                                                serverHost: "vpn.example.net"), ".ovpn")
        XCTAssertEqual(ProfileCheck.displayName(typed: nil, profileNames: ["", "VPN.example.net"], fileName: nil,
                                                serverHost: "vpn.example.net"), "vpn.example.net")
    }
}

final class ProfileScannerTests: XCTestCase {
    private func files(_ text: String) -> [String] {
        ProfileScanner.scan(text).fileReferences
    }

    func testInlineBlocksAreContent() {
        XCTAssertEqual(files("<ca>\nca inside.crt\n</ca>\ncert outside.crt\n"), ["outside.crt"])
        // A close tag must be the whole line.
        XCTAssertEqual(files("<ca>\n </ca>\nca inside.crt\n</ca>\n"), [])
        // Tags are case-sensitive.
        XCTAssertEqual(files("<CA>\nca inside.crt\n</ca>\n</CA>\nkey k.key\n"), ["k.key"])
    }

    func testComments() {
        XCTAssertEqual(files("# ca a.crt\n; cert b.crt\n   # key c.key\n"), [])
        XCTAssertEqual(files("key k.key # the key\ncert c.crt;comment\n"), ["k.key", "c.crt"])
        XCTAssertEqual(files("key \"a#b.key\"\ncert 'c;d.crt'\n"), ["a#b.key", "c;d.crt"])
    }

    func testQuotingAndEscapes() {
        XCTAssertEqual(files("ca \"my file.crt\"\n"), ["my file.crt"])
        XCTAssertEqual(files("ca 'it\"s.crt'\n"), ["it\"s.crt"])
        XCTAssertEqual(files("cert my\\ file.crt\n"), ["my file.crt"])
        XCTAssertEqual(files("key C:\\\\keys\\\\client.key\n"), ["C:\\keys\\client.key"])
        XCTAssertEqual(ProfileScanner.words(of: "  a  \"b c\"d 'e'  "), ["a", "b cd", "e"])
    }

    func testInlineMarkerAndCase() {
        XCTAssertEqual(files("ca [inline]\ncert [INLINE]\n"), [])
        // Directive names are case-sensitive, as in the core.
        XCTAssertEqual(files("CA upper.crt\nCert mixed.crt\n"), [])
    }

    func testLineEndings() {
        XCTAssertEqual(files("ca ca.crt\r\ncert c.crt\r\n"), ["ca.crt", "c.crt"])
        XCTAssertEqual(files("<ca>\r\nca inside.crt\r\n</ca>\r\nkey k.key\r\n"), ["k.key"])
    }

    func testConnectionBlocks() {
        let text = """
            <connection>
            remote vpn.example.net 1194 udp
            http-proxy proxy.example.net 8080 proxy-login.txt
            </connection>
            <connection>
            remote vpn.example.net 443 tcp
            http-proxy proxy.example.net 8080 auto
            </connection>
            """
        XCTAssertEqual(files(text), ["proxy-login.txt"])
    }

    func testOtherFileDirectives() {
        let text = """
            extra-certs chain.pem
            dh dh.pem
            pkcs12 client.p12
            tls-crypt tc.key
            tls-crypt-v2 tc2.key
            secret static.key 0
            crl-verify crls dir
            http-proxy-user-pass proxy.txt
            remote vpn.example.net
            ca
            """
        XCTAssertEqual(files(text), ["chain.pem", "dh.pem", "client.p12", "tc.key", "tc2.key", "static.key", "crls",
                                     "proxy.txt"])
    }

    func testSignInFindings() {
        XCTAssertEqual(ProfileScanner.scan("auth-user-pass\n").userPass, .asked)
        XCTAssertEqual(ProfileScanner.scan("auth-user-pass [inline]\n").userPass, .asked)
        XCTAssertEqual(ProfileScanner.scan("auth-user-pass creds.txt\n").userPass, .file("creds.txt"))
        XCTAssertTrue(ProfileScanner.scan("auth-user-pass creds.txt\n").fileReferences.isEmpty)
        XCTAssertNil(ProfileScanner.scan("# auth-user-pass\n").userPass)
        XCTAssertTrue(ProfileScanner.scan("askpass pw.txt\n").fileReferences.isEmpty)
        // The last auth-user-pass counts, as in the core.
        let scan = ProfileScanner.scan("auth-user-pass creds.txt\n<auth-user-pass>\nuser\n\n</auth-user-pass>\n")
        XCTAssertEqual(scan.userPass, .inline(lines: 2))
        XCTAssertTrue(scan.hasEmbeddedCredentials)
        XCTAssertFalse(ProfileScanner.scan("<auth-user-pass>\nuser\n</auth-user-pass>\n").hasEmbeddedCredentials)
    }

    func testClientCertificate() {
        XCTAssertTrue(ProfileScanner.scan("<cert>\nx\n</cert>\n").usesClientCertificate)
        XCTAssertTrue(ProfileScanner.scan("<pkcs12>\nx\n</pkcs12>\n").usesClientCertificate)
        XCTAssertFalse(ProfileScanner.scan("<key>\nx\n</key>\n").usesClientCertificate)
        XCTAssertFalse(ProfileScanner.scan("<cert>\nx\n</cert>\nsetenv CLIENT_CERT 0\n").usesClientCertificate)
        XCTAssertFalse(ProfileScanner.scan("<cert>\nx\n</cert>\nsetenv \"CLIENT_CERT\" '0'\n").usesClientCertificate)
        XCTAssertFalse(ProfileScanner.scan("<cert>\nx\n</cert>\nclient-cert-not-required\n").usesClientCertificate)
        // The last setenv counts; names and values are compared exactly, as in the core.
        XCTAssertTrue(ProfileScanner.scan("<cert>\nx\n</cert>\nsetenv CLIENT_CERT 0\nsetenv CLIENT_CERT 1\n")
            .usesClientCertificate)
        XCTAssertTrue(ProfileScanner.scan("<cert>\nx\n</cert>\nsetenv client_cert 0\n").usesClientCertificate)
        XCTAssertTrue(ProfileScanner.scan("<cert>\nx\n</cert>\n# setenv CLIENT_CERT 0\n").usesClientCertificate)
        // A certificate inside a connection block is no client certificate of the profile.
        XCTAssertFalse(ProfileScanner.scan("<connection>\n<cert>\nx\n</cert>\n</connection>\n").usesClientCertificate)
    }

    func testSetenvValues() {
        XCTAssertEqual(ProfileScanner.scan("setenv USERNAME \"a b\"\n").setenvUserName, "a b")
        XCTAssertNil(ProfileScanner.scan("setenv USERNAME\n").setenvUserName)
        XCTAssertNil(ProfileScanner.scan("").allowsPasswordSave)
        XCTAssertEqual(ProfileScanner.scan("setenv ALLOW_PASSWORD_SAVE 0\n").allowsPasswordSave, false)
        XCTAssertEqual(ProfileScanner.scan("setenv ALLOW_PASSWORD_SAVE 0\nsetenv ALLOW_PASSWORD_SAVE 1\n")
            .allowsPasswordSave, true)
        // The directive counts over the setenv, wherever it stands.
        XCTAssertEqual(ProfileScanner.scan("allow-password-save 1\nsetenv ALLOW_PASSWORD_SAVE 0\n").allowsPasswordSave,
                       true)
        XCTAssertNil(ProfileScanner.scan("setenv ALLOW_PASSWORD_SAVE yes\n").allowsPasswordSave)
    }
}

// MARK: - A real profile

/// Checks a real profile given by path against an expectation, for profiles that cannot
/// be part of the tests. Skipped unless both variables are set:
///
///     PROFILE_CHECK_FILE=/path/to/profile.ovpn \
///     PROFILE_CHECK_EXPECT=certificate,userpass,challenge,keypassword,save \
///     swift test --filter RealProfileCheckTests
///
/// PROFILE_CHECK_FILE is the path of the profile. PROFILE_CHECK_EXPECT is a comma-separated
/// set of the words `certificate` (uses a client certificate), `userpass` (asks for a user
/// name and password), `challenge` (has a static challenge), `keypassword` (the private key
/// needs a password) and `save` (allows saving passwords); the requirements must match it
/// exactly, and an empty value expects none of them. Nothing of the profile's content is
/// printed, not even when the check fails.
final class RealProfileCheckTests: XCTestCase {
    static let words: Set<String> = ["certificate", "userpass", "challenge", "keypassword", "save"]

    func testRealProfile() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["PROFILE_CHECK_FILE"], let expectation = environment["PROFILE_CHECK_EXPECT"] else {
            throw XCTSkip("Set PROFILE_CHECK_FILE and PROFILE_CHECK_EXPECT to check a real profile.")
        }
        let expected = Set(expectation.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
        let unknown = expected.subtracting(Self.words)
        guard unknown.isEmpty else {
            return XCTFail("Unknown words in PROFILE_CHECK_EXPECT: \(unknown.sorted().joined(separator: ","))")
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            return XCTFail("The file in PROFILE_CHECK_FILE cannot be read.")
        }
        let signIn: SignInRequirements
        switch ProfileCheck.check(data) {
        case .success(let candidate):
            signIn = candidate.signIn
        case .failure(let refusal):
            // The kind of refusal only: file names and the core's message may quote the profile.
            return XCTFail("Refused: \(Self.kind(of: refusal))")
        }
        var found = Set<String>()
        if signIn.clientCertificate { found.insert("certificate") }
        if signIn.userNameAndPassword { found.insert("userpass") }
        if signIn.staticChallenge != nil { found.insert("challenge") }
        if signIn.privateKeyPassword { found.insert("keypassword") }
        if signIn.allowsPasswordSave { found.insert("save") }
        XCTAssertEqual(found.sorted().joined(separator: ","), expected.sorted().joined(separator: ","),
                       "found (left) and expected (right) differ")
    }

    private static func kind(of refusal: ProfileRefusal) -> String {
        switch refusal {
        case .notText: "not text"
        case .empty: "empty"
        case .tooLarge: "too large"
        case .refersToFiles(let files): "refers to \(files.count) separate files"
        case .needsExternalCertificate: "needs an external certificate"
        case .unreadable: "the core cannot read it"
        case .unusableDirectives(let names): "has directives the core cannot use: \(names.joined(separator: ", "))"
        case .certificateExpired: "its certificate has expired"
        }
    }
}
