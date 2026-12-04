#if os(macOS)
import AppCore
import AppKit
import CryptoKit
import Foundation
import Shared
import WebKit
import XCTest

@testable import ImportServer

/// A WebKit view with the page from the real server on 127.0.0.1. A page from a private
/// address does not get crypto.subtle, so a script at document start removes it.
@MainActor
final class PageDriver {
    let webView: WKWebView
    private let navigation = NavigationWaiter()

    static let removeSubtle = """
        (() => {
          try { Object.defineProperty(Crypto.prototype, 'subtle', { get: () => undefined, configurable: true }); } catch (e) {}
          try { Object.defineProperty(window.crypto, 'subtle', { value: undefined, configurable: true }); } catch (e) {}
        })();
        """

    init(extraScript: String? = nil, width: CGFloat = 390, height: CGFloat = 780) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        for source in [Self.removeSubtle] + (extraScript.map { [$0] } ?? []) {
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        webView.navigationDelegate = navigation
        webView.appearance = NSAppearance(named: .aqua)
    }

    /// Loads `url` and waits until the page script has run (or, with `waitForScript` false,
    /// until the document has loaded).
    func load(_ url: URL, waitForScript: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            navigation.continuation = continuation
            webView.load(URLRequest(url: url))
        }
        let condition = waitForScript
            ? "document.readyState === 'complete' && document.getElementById('page') && document.getElementById('page').dataset.state !== 'loading'"
            : "document.readyState === 'complete' && document.getElementById('page') !== null"
        try await waitFor(condition, file: file, line: line)
    }

    struct ScriptError: LocalizedError {
        var message: String
        var errorDescription: String? { "script error: \(message)" }
    }

    /// Runs `body` as an async function in the page. The result travels as JSON; an exception
    /// comes back as ScriptError with its message.
    @discardableResult
    func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        let wrapped = """
            try {
              return JSON.stringify({ value: await (async () => { \(body) \n})() });
            } catch (e) {
              return JSON.stringify({ error: String(e && e.stack ? e.message + ' ' + e.stack : e) });
            }
            """
        let result = try await webView.callAsyncJavaScript(wrapped, arguments: arguments, in: nil, contentWorld: .page)
        guard let json = result as? String,
              let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        if let error = object["error"] as? String { throw ScriptError(message: error) }
        return object["value"]
    }

    func string(_ body: String, _ arguments: [String: Any] = [:]) async throws -> String {
        (try await run(body, arguments) as? String) ?? ""
    }

    func waitFor(_ condition: String, timeout: Duration = .seconds(15),
                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let value = try? await run("return Boolean(\(condition));") as? Bool, value { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting until \(condition)", file: file, line: line)
        throw NotStarted()
    }

    /// Chooses a file in the page's file field, as the user would.
    func choose(_ data: Data, named name: String) async throws {
        try await run("""
            const bytes = Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
            const transfer = new DataTransfer();
            transfer.items.add(new File([bytes], name));
            const input = document.getElementById('file');
            input.files = transfer.files;
            input.dispatchEvent(new Event('change', { bubbles: true }));
            """, ["data": data.base64EncodedString(), "name": name])
    }

    /// Presses "Send to Apple TV" and returns the message the page shows.
    func send(file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        try await run("document.getElementById('message').textContent = ''; document.getElementById('send').click();")
        let message = "document.getElementById('message')"
        try await waitFor("\(message).textContent !== '' && \(message).textContent !== 'Sending…'", file: file, line: line)
        return try await string("return \(message).textContent;")
    }

    /// Presses "Send to Apple TV" and waits until the sign-in step is shown.
    func sendToSignIn(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await run("document.getElementById('send').click();")
        try await waitFor("!document.getElementById('sign-in').hidden", file: file, line: line)
    }

    /// Presses a button of the sign-in step ("continue" or "later") and returns the message
    /// the step shows.
    func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        try await run("document.getElementById('sign-in-message').textContent = ''; document.getElementById(id).click();",
                      ["id": id])
        let message = "document.getElementById('sign-in-message')"
        try await waitFor("\(message).textContent !== '' && \(message).textContent !== 'Sending…'", file: file, line: line)
        return try await string("return \(message).textContent;")
    }

    /// The ids of the sign-in step's parts that are shown, in page order.
    func shownSignInParts() async throws -> [String] {
        (try await run("""
            const ids = ['user-name-field', 'fixed-user-name-field', 'password-field', 'key-password-field', 'save-field',
                         'save-note', 'code-note'];
            return ids.filter((id) => !document.getElementById(id).hidden);
            """) as? [String]) ?? []
    }

    func text(of id: String) async throws -> String {
        try await string("return document.getElementById(id).textContent;", ["id": id])
    }

    func type(_ text: String, into id: String) async throws {
        try await run("const field = document.getElementById(id); field.value = text; field.dispatchEvent(new Event('input'));",
                      ["id": id, "text": text])
    }

    /// Saves a PNG of the view if IMPORT_PAGE_SNAPSHOT_DIR names a folder.
    func snapshot(named name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["IMPORT_PAGE_SNAPSHOT_DIR"], !folder.isEmpty else { return }
        let image = try await webView.takeSnapshot(configuration: nil)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}

/// Resumes when a navigation in the view has finished or failed. A change of the part
/// after "#" alone is no navigation; the page reloads itself then.
@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

/// XCTest's assertions take autoclosures, which cannot await; these take values.
private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                       file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(actual, expected, message, file: file, line: line)
}

private func unwrap<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

/// Hex helpers for the test vectors.
private func hex(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

@MainActor
final class PageTests: XCTestCase {
    private var session: ImportSession!
    private var port: UInt16 = 0

    override func tearDown() async throws {
        session?.stop()
        session = nil
    }

    private let clock = TestClock()

    private func start(tap: HTTPServer.Tap? = nil, code: String? = nil, ipv6: Bool = false) async throws {
        (session, port) = try await startedSession(tap: tap, code: code, clock: clock, ipv6: ipv6)
    }

    private func url(withCode: Bool = true) throws -> URL {
        let invitation = try XCTUnwrap(session.invitation)
        return try XCTUnwrap(URL(string: withCode ? invitation.qrText : invitation.address + "/"))
    }

    private func candidate() -> ProfileCandidate? {
        if case .received(let candidate) = session.state { return candidate }
        return nil
    }

    // MARK: The page's HPKE code

    /// RFC 9180, Appendix A.2.1: DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, ChaCha20Poly1305,
    /// base mode. Values copied from the RFC text.
    func testRFC9180Vectors() async throws {
        try await start()
        let page = PageDriver()
        try await page.load(try url())
        assertEqual(try await page.string("return typeof crypto.subtle;"), "undefined")

        let info = "4f6465206f6e2061204772656369616e2055726e"
        let skEm = "f4ec9b33b792c372c1d2c2063507b684ef925b8c75a42dbcbf57d63ccd381600"
        let pkRm = "4310ee97d88cc1f088a5576c77ab0cf5c3ac797f3d95139c6c84b5429c59662a"
        let pt = "4265617574792069732074727574682c20747275746820626561757479"

        let result = try unwrap(try await page.run("""
            const m = await import('/assets/hpke.js');
            const fromHex = (s) => Uint8Array.from(s.match(/../g) || [], (h) => parseInt(h, 16));
            const toHex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
            const s = m.setupBaseSender(fromHex(pkRm), fromHex(info), fromHex(skEm));
            const encryptions = {};
            for (let seq = 0; seq <= 256; seq++) {
              const aad = new TextEncoder().encode('Count-' + seq);
              const ct = s.context.seal(aad, fromHex(pt));
              if ([0, 1, 2, 4, 255, 256].includes(seq)) encryptions[seq] = toHex(ct);
            }
            const exportOf = (context) => toHex(s.context.export(fromHex(context), 32));
            return {
              enc: toHex(s.enc),
              sharedSecret: toHex(s.sharedSecret),
              keyScheduleContext: toHex(s.schedule.keyScheduleContext),
              secret: toHex(s.schedule.secret),
              key: toHex(s.schedule.key),
              baseNonce: toHex(s.schedule.baseNonce),
              exporterSecret: toHex(s.schedule.exporterSecret),
              encryptions,
              exports: [exportOf(''), exportOf('00'), exportOf('54657374436f6e74657874')],
            };
            """, ["info": info, "skEm": skEm, "pkRm": pkRm, "pt": pt]) as? [String: Any])

        XCTAssertEqual(result["enc"] as? String, "1afa08d3dec047a643885163f1180476fa7ddb54c6a8029ea33f95796bf2ac4a")
        XCTAssertEqual(result["sharedSecret"] as? String, "0bbe78490412b4bbea4812666f7916932b828bba79942424abb65244930d69a7")
        XCTAssertEqual(result["keyScheduleContext"] as? String,
                       "00431df6cd95e11ff49d7013563baf7f11588c75a6611ee2a4404a49306ae4cfc5b69c5718a60cc5876c358d3f7fc31ddb598503f67be58ea1e798c0bb19eb9796")
        XCTAssertEqual(result["secret"] as? String, "5b9cd775e64b437a2335cf499361b2e0d5e444d5cb41a8a53336d8fe402282c6")
        XCTAssertEqual(result["key"] as? String, "ad2744de8e17f4ebba575b3f5f5a8fa1f69c2a07f6e7500bc60ca6e3e3ec1c91")
        XCTAssertEqual(result["baseNonce"] as? String, "5c4d98150661b848853b547f")
        XCTAssertEqual(result["exporterSecret"] as? String, "a3b010d4994890e2c6968a36f64470d3c824c8f5029942feb11e7a74b2921922")
        let encryptions = try XCTUnwrap(result["encryptions"] as? [String: String])
        XCTAssertEqual(encryptions, [
            "0": "1c5250d8034ec2b784ba2cfd69dbdb8af406cfe3ff938e131f0def8c8b60b4db21993c62ce81883d2dd1b51a28",
            "1": "6b53c051e4199c518de79594e1c4ab18b96f081549d45ce015be002090bb119e85285337cc95ba5f59992dc98c",
            "2": "71146bd6795ccc9c49ce25dda112a48f202ad220559502cef1f34271e0cb4b02b4f10ecac6f48c32f878fae86b",
            "4": "63357a2aa291f5a4e5f27db6baa2af8cf77427c7c1a909e0b37214dd47db122bb153495ff0b02e9e54a50dbe16",
            "255": "18ab939d63ddec9f6ac2b60d61d36a7375d2070c9b683861110757062c52b8880a5f6b3936da9cd6c23ef2a95c",
            "256": "7a4a13e9ef23978e2c520fd4d2e757514ae160cd0cd05e556ef692370ca53076214c0c40d4c728d6ed9e727a5b",
        ])
        XCTAssertEqual(result["exports"] as? [String], [
            "4bbd6243b8bb54cec311fac9df81841b6fd61f56538a775e7c80a9f40160606e",
            "8c1df14732580e5501b00f82b10a1647b40713191b7c1240ac80e2b68808ba69",
            "5acb09211139c43b3090489a9da433e8a30ee7188ba8b0a9a1ccf0c229283e53",
        ])

        // CryptoKit opens the RFC's ciphertext with the RFC's recipient key: both sides agree.
        let skRm = "8057991eef8f1f1af18f4a9491d16a1ce333f695d4db8e38da75975c4478e0fb"
        var recipient = try HPKE.Recipient(privateKey: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex(skRm)),
                                           ciphersuite: .Curve25519_SHA256_ChachaPoly, info: hex(info),
                                           encapsulatedKey: hex("1afa08d3dec047a643885163f1180476fa7ddb54c6a8029ea33f95796bf2ac4a"))
        XCTAssertEqual(try recipient.open(hex(encryptions["0"]!), authenticating: Data("Count-0".utf8)), hex(pt))
    }

    func testLowOrderKeyIsRefused() async throws {
        try await start()
        let page = PageDriver()
        try await page.load(try url())
        let outcome = try await page.string("""
            const m = await import('/assets/hpke.js');
            try { m.setupBaseSender(new Uint8Array(32), new Uint8Array(0)); return 'accepted'; } catch (e) { return 'refused'; }
            """)
        XCTAssertEqual(outcome, "refused")
    }

    /// Sealed in the page's script and opened with CryptoKit; the answer sealed with
    /// CryptoKit and opened in the page's script.
    func testBothDirectionsWithCryptoKit() async throws {
        try await start()
        let page = PageDriver()
        try await page.load(try url())
        var receiver = UploadReceiver(code: "004217")
        let fileText = Profiles.good + "# ünïcode ✓\n"
        let sealed = try unwrap(try await page.run("""
            const m = await import('/assets/hpke.js');
            const upload = m.sealUpload({ publicKey: m.base64ToBytes(key), code, fileBytes: new TextEncoder().encode(text),
                                          fileName: 'Büro.ovpn', typedName: 'Office ✓' });
            return { body: m.bytesToBase64(upload.body), answerKey: m.bytesToBase64(upload.answerKey) };
            """, ["key": receiver.publicKey.base64EncodedString(), "code": "004217", "text": fileText]) as? [String: String])
        let body = try XCTUnwrap(Data(base64Encoded: sealed["body"] ?? ""))
        guard case .success(let opened) = receiver.open(body) else { return XCTFail("CryptoKit did not open the upload") }
        XCTAssertEqual(opened.message, UploadMessage(file: Data(fileText.utf8), fileName: "Büro.ovpn", typedName: "Office ✓"))
        XCTAssertEqual(opened.answerKey.withUnsafeBytes { Data($0) }, Data(base64Encoded: sealed["answerKey"] ?? ""))

        let answer = try UploadReceiver.sealAnswer(UploadAnswer.refused(.refersToFiles(["ca.crt"])).json(), with: opened.answerKey)
        let decoded = try unwrap(try await page.run("""
            const m = await import('/assets/hpke.js');
            return m.openAnswer(m.base64ToBytes(key), sealed);
            """, ["key": sealed["answerKey"]!, "sealed": answer.base64EncodedString()]) as? [String: Any])
        XCTAssertEqual(decoded as NSDictionary, ["result": "refused", "reason": "refers-to-files", "files": ["ca.crt"]])

        // An answer under another key is refused by the page's script.
        let forged = try UploadReceiver.sealAnswer(UploadAnswer.accepted.json(), with: SymmetricKey(size: .bits256))
        let forgedOutcome = try await page.string("""
            const m = await import('/assets/hpke.js');
            try { m.openAnswer(m.base64ToBytes(key), sealed); return 'opened'; } catch (e) { return 'refused'; }
            """, ["key": sealed["answerKey"]!, "sealed": forged.base64EncodedString()])
        XCTAssertEqual(forgedOutcome, "refused")

        // Sealed with another code: CryptoKit cannot open it.
        let wrong = try unwrap(try await page.string("""
            const m = await import('/assets/hpke.js');
            return m.bytesToBase64(m.sealUpload({ publicKey: m.base64ToBytes(key), code: '004218', fileBytes: new Uint8Array([1]),
                                                  fileName: '', typedName: '' }).body);
            """, ["key": receiver.publicKey.base64EncodedString()]))
        XCTAssertEqual(receiver.open(try XCTUnwrap(Data(base64Encoded: wrong))).failure, .decryption)
    }

    // MARK: The whole flow

    func testAcceptedFromTheQRCode() async throws {
        let recorder = ByteRecorder()
        try await start(tap: recorder.tap, code: secretTestCode)
        let page = PageDriver()
        try await page.load(try url(withCode: true))
        assertEqual(try await page.string("return document.querySelector('h1').textContent;"),
                       "Example App on \"Living Room\"")
        assertEqual(try await page.string("return String(document.getElementById('code-field').hidden);"), "true")
        try await page.snapshot(named: "import-page-empty")

        try await page.choose(Data(Profiles.good.utf8), named: "Secret Office.ovpn")
        assertEqual(try await page.string("return document.getElementById('name').value;"), "Secret Office")
        try await page.type("Typed Secret Name", into: "name")
        let message = try await page.send()
        XCTAssertEqual(message, "Sent. Continue on your Apple TV.")
        try await page.snapshot(named: "import-page-sent")

        let received = try XCTUnwrap(candidate())
        XCTAssertEqual(received.name, "Typed Secret Name")
        XCTAssertEqual(received.serverHost, "vpn.example.net")
        XCTAssertEqual(received.text, Profiles.good)
        assertEqual(try await page.string("return String(document.getElementById('send').disabled);"), "true")

        // Every byte of every request and response, page and libraries included.
        assertNoSecrets(in: recorder.all, profile: Profiles.good, names: ["Secret Office", "Typed Secret Name"],
                        code: secretTestCode)
    }

    /// The page from an IPv6 address in brackets, as the QR code carries it: it loads its
    /// scripts and sends the profile.
    func testAcceptedOverIPv6() async throws {
        try await start(ipv6: true)
        let invitation = try XCTUnwrap(session.invitation)
        XCTAssertEqual(invitation.qrText, "http://[::1]:\(port)#\(invitation.code)")
        let page = PageDriver()
        try await page.load(try url(withCode: true))
        assertEqual(try await page.string("return location.host;"), "[::1]:\(port)")
        assertEqual(try await page.string("return String(document.getElementById('code-field').hidden);"), "true")
        try await page.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        assertEqual(try await page.send(), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(candidate()?.name, "home")
        XCTAssertEqual(candidate()?.text, Profiles.good)
    }

    func testTypedCodeAndPrefilledName() async throws {
        try await start()
        let page = PageDriver()
        try await page.load(try url(withCode: false))
        assertEqual(try await page.string("return String(document.getElementById('code-field').hidden);"), "false")
        try await page.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        assertEqual(try await page.send(), "Enter the six-digit code shown on your Apple TV.")
        let code = try XCTUnwrap(session.invitation?.code)
        try await page.type("\(code.prefix(3)) \(code.suffix(3))", into: "code")
        try await page.snapshot(named: "import-page-typed-code")
        assertEqual(try await page.send(), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(candidate()?.name, "home")
    }

    func testRefusalsOnThePage() async throws {
        try await start()
        let invitation = try XCTUnwrap(session.invitation)
        let page = PageDriver()
        try await page.load(try url())
        // The page writes the expiry date in the browser's own format.
        let expiry = try await page.string(
            "return new Date('2025-02-22T12:00:00Z').toLocaleDateString(undefined, "
                + "{ day: 'numeric', month: 'long', year: 'numeric' });")
        XCTAssertTrue(expiry.contains("2025"), expiry)
        let expected: [String: String] = [
            "certificate-expired": "The certificate in this profile expired on \(expiry). Ask for a new profile.",
            "not-text": "This file is not a profile. Choose an .ovpn file.",
            "empty": "This file is not a profile. Choose an .ovpn file.",
            "refers-to-files": "This profile refers to separate files: ca.crt, client.crt, client.key. Choose a profile that contains its certificates and keys.",
            "needs-external-certificate": "This profile has no client certificate and key of its own.",
            "too-large": "This file is too large to be a profile.",
            "unusable-directives": "This profile has lines that this app cannot use: topology, verify-hash.",
        ]
        for profile in Profiles.refused {
            try await page.choose(profile.data, named: "\(profile.name).ovpn")
            let message = try await page.send()
            if profile.reason == "unreadable" {
                XCTAssertTrue(message.hasPrefix("This profile cannot be read: "), message)
                XCTAssertGreaterThan(message.count, "This profile cannot be read: ".count)
            } else {
                XCTAssertEqual(message, expected[profile.reason], profile.name)
            }
            if profile.reason == "refers-to-files" { try await page.snapshot(named: "import-page-refused") }
        }
        try await page.choose(Data(Profiles.unusableDirective.utf8), named: "one.ovpn")
        assertEqual(try await page.send(), "This profile has a line that this app cannot use: no-iv.")
        // None of them used up the code; the next file is accepted.
        XCTAssertEqual(session.invitation, invitation)
        try await page.choose(Data(Profiles.good.utf8), named: "good.ovpn")
        assertEqual(try await page.send(), "Sent. Continue on your Apple TV.")
        XCTAssertNotNil(candidate())
    }

    func testWrongCodesThenOldPageMustReload() async throws {
        try await start()
        let first = try XCTUnwrap(session.invitation)
        let wrong = first.code == "000000" ? "000001" : "000000"
        let oldPage = PageDriver()
        try await oldPage.load(try url(withCode: false))
        let page = PageDriver()
        try await page.load(try url(withCode: false))
        try await page.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        try await page.type(wrong, into: "code")
        for _ in 1...4 {
            assertEqual(try await page.send(), "The code is wrong. Check the code on your Apple TV and try again.")
        }
        XCTAssertEqual(session.invitation, first)
        let expired = "This code has expired. Reload this page and enter the new code shown on your Apple TV, or scan its new QR code."
        assertEqual(try await page.send(), expired)
        let second = try XCTUnwrap(session.invitation)
        XCTAssertNotEqual(second, first)

        // The page loaded before the change is told to reload, even with the new code.
        try await oldPage.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        try await oldPage.type(second.code, into: "code")
        assertEqual(try await oldPage.send(), expired)
        XCTAssertEqual(session.invitation, second)

        // After a reload the new code is refused for a pause, then works.
        try await oldPage.load(try url(withCode: true))
        try await oldPage.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        assertEqual(try await oldPage.send(), "Too many wrong codes. Wait a moment and try again.")
        clock.advance(by: .seconds(2))
        assertEqual(try await oldPage.send(), "Sent. Continue on your Apple TV.")
    }

    func testChangedByteAndSecondSend() async throws {
        try await start()
        let page = PageDriver()
        try await page.load(try url())
        // Flip one byte of the next upload on its way out, and keep a copy of each body.
        try await page.run("""
            const original = window.fetch;
            window.flipNext = true;
            window.fetch = (url, options) => {
              const body = new Uint8Array(options.body);
              if (window.flipNext) { body[body.length - 20] ^= 1; window.flipNext = false; }
              window.lastBody = body;
              return original(url, Object.assign({}, options, { body }));
            };
            """)
        try await page.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        assertEqual(try await page.send(), "The code is wrong. Check the code on your Apple TV and try again.")
        XCTAssertNil(candidate())
        assertEqual(try await page.send(), "Sent. Continue on your Apple TV.")
        XCTAssertNotNil(candidate())
        // The same upload, sent again after it was accepted.
        let again = try await page.string("""
            const response = await fetch('/upload', { method: 'POST', headers: { 'Content-Type': 'application/octet-stream' },
                                                      body: window.lastBody });
            return (await response.json()).error;
            """)
        XCTAssertEqual(again, "already-received")
        // A page loaded now says so.
        try await page.load(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/")))
        assertEqual(try await page.string("return document.getElementById('message').textContent;"),
                       "A profile was already received. Continue on your Apple TV.")
    }

    // MARK: Sign-in step

    private static let userNameAndPasswordHeading = "This profile needs a user name and password."
    private static let notTaken = "The Apple TV did not take the sign-in details. "
        + "If the profile is already added there, enter them on the Apple TV when you connect."

    /// Loads the page, sends `profile` and waits for the sign-in step.
    private func pageAtSignIn(_ profile: String, tap: HTTPServer.Tap? = nil, code: String? = nil,
                              dark: Bool = false) async throws -> PageDriver {
        try await start(tap: tap, code: code)
        let page = PageDriver()
        if dark { page.webView.appearance = NSAppearance(named: .darkAqua) }
        try await page.load(try url())
        try await page.choose(Data(profile.utf8), named: "work.ovpn")
        try await page.sendToSignIn()
        XCTAssertTrue(session.expectsCredentials)
        assertEqual(try await page.string("return String(document.getElementById('form').hidden);"), "true")
        return page
    }

    func testSignInWithUserNameAndPassword() async throws {
        let recorder = ByteRecorder()
        let page = try await pageAtSignIn(Profiles.userNameAndPassword, tap: recorder.tap, code: secretTestCode)
        assertEqual(try await page.text(of: "sign-in-heading"), Self.userNameAndPasswordHeading)
        assertEqual(try await page.shownSignInParts(), ["user-name-field", "password-field", "save-field"])
        assertEqual(try await page.string("return String(document.getElementById('save').checked);"), "true")
        assertEqual(try await page.text(of: "continue"), "Continue")
        assertEqual(try await page.text(of: "later"), "Enter later on the TV")
        try await page.type("secret-user-jane", into: "user-name")
        try await page.type("secret-pässwörd ✓", into: "password")
        try await page.snapshot(named: "import-page-sign-in")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        try await page.snapshot(named: "import-page-sign-in-sent")
        XCTAssertEqual(session.candidate?.credentials,
                       StoredCredentials(userName: "secret-user-jane", password: "secret-pässwörd ✓"))
        XCTAssertFalse(session.expectsCredentials)
        assertEqual(try await page.string("return String(document.getElementById('continue').disabled);"), "true")
        assertNoSecrets(in: recorder.all, profile: Profiles.userNameAndPassword, names: ["work"],
                        secrets: ["secret-user-jane", "secret-p"], code: secretTestCode)
    }

    func testSignInWithSavingTurnedOff() async throws {
        let page = try await pageAtSignIn(Profiles.userNameAndPassword)
        try await page.type("jane", into: "user-name")
        try await page.type("secret", into: "password")
        try await page.run("document.getElementById('save').click();")
        assertEqual(try await page.string("return String(document.getElementById('password').disabled);"), "true")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(userName: "jane"))
    }

    func testSignInWhenSavingIsNotAllowed() async throws {
        let page = try await pageAtSignIn(Profiles.passwordSaveNotAllowed)
        assertEqual(try await page.text(of: "sign-in-heading"), Self.userNameAndPasswordHeading)
        assertEqual(try await page.shownSignInParts(), ["user-name-field", "save-note"])
        assertEqual(try await page.text(of: "save-note"),
                    "This profile does not allow saving the password. Your Apple TV asks for it each time you connect.")
        try await page.type("jane", into: "user-name")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(userName: "jane"))
    }

    func testSignInWithAFixedUserName() async throws {
        let page = try await pageAtSignIn(Profiles.fixedUserName)
        assertEqual(try await page.text(of: "sign-in-heading"), Self.userNameAndPasswordHeading)
        assertEqual(try await page.shownSignInParts(), ["fixed-user-name-field", "password-field", "save-field"])
        assertEqual(try await page.text(of: "fixed-user-name"), "alice")
        try await page.type("secret", into: "password")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(password: "secret"))
    }

    func testSignInWithAPrivateKeyPasswordOnly() async throws {
        let page = try await pageAtSignIn(Profiles.privateKeyPassword)
        assertEqual(try await page.text(of: "sign-in-heading"), "The private key in this profile is protected by a password.")
        assertEqual(try await page.shownSignInParts(), ["key-password-field", "save-field"])
        try await page.type("key secret", into: "key-password")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(privateKeyPassword: "key secret"))
    }

    func testSignInWithUserNamePasswordAndKeyPassword() async throws {
        let page = try await pageAtSignIn(Profiles.userNameAndPasswordAndKey)
        assertEqual(try await page.text(of: "sign-in-heading"),
                    "This profile needs a user name and password, and its private key is protected by a password.")
        assertEqual(try await page.shownSignInParts(), ["user-name-field", "password-field", "key-password-field", "save-field"])
        try await page.type("jane", into: "user-name")
        try await page.type("secret", into: "password")
        try await page.type("key secret", into: "key-password")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials,
                       StoredCredentials(userName: "jane", password: "secret", privateKeyPassword: "key secret"))
    }

    func testSignInWithAStaticChallenge() async throws {
        let page = try await pageAtSignIn(Profiles.staticChallenge)
        assertEqual(try await page.text(of: "sign-in-heading"), Self.userNameAndPasswordHeading)
        assertEqual(try await page.shownSignInParts(), ["user-name-field", "password-field", "save-field", "code-note"])
        assertEqual(try await page.text(of: "code-note"), "Your Apple TV asks for the code each time you connect.")
        // The challenge's own text is not on the page.
        let pageText = try await page.string("return document.body.innerText;")
        XCTAssertFalse(pageText.contains("Enter your PIN"))
        try await page.type("jane", into: "user-name")
        try await page.type("secret", into: "password")
        assertEqual(try await page.press("continue"), "Sent. Continue on your Apple TV.")
        XCTAssertEqual(session.candidate?.credentials, StoredCredentials(userName: "jane", password: "secret"))
    }

    func testNoSignInStepWhenOnlyTheTVCanAsk() async throws {
        try await start()
        let cases = [
            (Profiles.fixedUserNameChallengeNoSave,
             "Sent. Continue on your Apple TV. It asks for the password and the code when you connect."),
            (Profiles.privateKeyPasswordNoSave,
             "Sent. Continue on your Apple TV. It asks for the password of the private key when you connect."),
            (Profiles.fixedUserNameKeyChallengeNoSave,
             "Sent. Continue on your Apple TV. It asks for the password, the password of the private key and the code "
                + "when you connect."),
            (Profiles.good, "Sent. Continue on your Apple TV."),
        ]
        for (profile, expected) in cases {
            let page = PageDriver()
            try await page.load(try url())
            try await page.choose(Data(profile.utf8), named: "home.ovpn")
            assertEqual(try await page.send(), expected)
            assertEqual(try await page.string("return String(document.getElementById('sign-in').hidden);"), "true")
            XCTAssertNotNil(session.candidate)
            XCTAssertFalse(session.expectsCredentials)
            if profile == Profiles.fixedUserNameChallengeNoSave { try await page.snapshot(named: "import-page-sent-tv-asks") }
            session.startNewRound()
        }
    }

    func testEnterLaterOnTheTV() async throws {
        let page = try await pageAtSignIn(Profiles.userNameAndPassword)
        try await page.type("jane", into: "user-name")
        assertEqual(try await page.press("later"), "Continue on your Apple TV.")
        assertEqual(try await page.string("return String(document.getElementById('continue').disabled);"), "true")
        XCTAssertNil(session.candidate?.credentials)

        // Continue with every field empty does the same and sends nothing.
        session.startNewRound()
        let second = PageDriver()
        try await second.load(try url())
        try await second.choose(Data(Profiles.userNameAndPassword.utf8), named: "work.ovpn")
        try await second.sendToSignIn()
        try await second.run("""
            window.posts = 0;
            const original = window.fetch;
            window.fetch = (...args) => { window.posts += 1; return original(...args); };
            """)
        assertEqual(try await second.press("continue"), "Continue on your Apple TV.")
        assertEqual(try await second.run("return window.posts;") as? Int, 0)
        XCTAssertNil(session.candidate?.credentials)
    }

    func testContinueAfterTheTVMovedOn() async throws {
        // The profile was added on the TV before Continue.
        let page = try await pageAtSignIn(Profiles.userNameAndPassword)
        session.stopExpectingCredentials()
        try await page.type("jane", into: "user-name")
        assertEqual(try await page.press("continue"), Self.notTaken)
        try await page.snapshot(named: "import-page-sign-in-not-taken")
        XCTAssertNil(session.candidate?.credentials)

        // Cancel on the TV started a new round: the page's key is stale.
        session.startNewRound()
        let second = PageDriver()
        try await second.load(try url())
        try await second.choose(Data(Profiles.userNameAndPassword.utf8), named: "work.ovpn")
        try await second.sendToSignIn()
        session.startNewRound()
        try await second.type("jane", into: "user-name")
        assertEqual(try await second.press("continue"), Self.notTaken)

        // The TV closed the screen: nothing answers any more.
        let third = PageDriver()
        try await third.load(try url())
        try await third.choose(Data(Profiles.userNameAndPassword.utf8), named: "work.ovpn")
        try await third.sendToSignIn()
        session.stop()
        try await third.type("jane", into: "user-name")
        assertEqual(try await third.press("continue"), Self.notTaken)
    }

    func testSignInDarkAppearanceSnapshot() async throws {
        let page = try await pageAtSignIn(Profiles.userNameAndPasswordAndKey, dark: true)
        try await page.type("jane", into: "user-name")
        try await page.snapshot(named: "import-page-sign-in-dark")
        assertEqual(try await page.string("return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';"),
                    "dark")
    }

    // MARK: Old browsers

    func testWithoutRandomNumbers() async throws {
        let recorder = ByteRecorder()
        try await start(tap: recorder.tap)
        let page = PageDriver(extraScript: "Object.defineProperty(Crypto.prototype, 'getRandomValues', { value: undefined });")
        try await page.load(try url())
        assertEqual(try await page.string("return document.getElementById('page').dataset.state;"), "old")
        try await assertTooOldShown(page)
    }

    func testWithoutModules() async throws {
        let recorder = ByteRecorder()
        try await start(tap: recorder.tap)
        // The libraries cannot load without TextEncoder, so the page script never runs.
        let page = PageDriver(extraScript: "delete window.TextEncoder;")
        try await page.load(try url(), waitForScript: false)
        try await assertTooOldShown(page)
        try await page.snapshot(named: "import-page-too-old")
        let requests = String(decoding: recorder.all.received, as: UTF8.self)
        XCTAssertFalse(requests.contains("POST"))
    }

    private func assertTooOldShown(_ page: PageDriver, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await page.waitFor("getComputedStyle(document.getElementById('too-old')).display === 'block'",
                               file: file, line: line)
        assertEqual(try await page.string("return document.getElementById('page').dataset.state;"), "old",
                    file: file, line: line)
        assertEqual(try await page.string("return getComputedStyle(document.getElementById('form')).display;"), "none",
                    file: file, line: line)
        assertEqual(try await page.string("return document.getElementById('too-old').textContent;"),
                    "This browser is too old to encrypt the profile. Use another device.", file: file, line: line)
    }

    func testDarkAppearanceSnapshot() async throws {
        try await start()
        let page = PageDriver()
        page.webView.appearance = NSAppearance(named: .darkAqua)
        try await page.load(try url())
        try await page.choose(Data(Profiles.good.utf8), named: "home.ovpn")
        try await page.snapshot(named: "import-page-dark")
        assertEqual(try await page.string("return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';"),
                       "dark")
    }
}

/// By hand: IMPORT_SERVER_TRIAL=1 swift test --filter ImportServerTests.ManualTrial
/// serves the page on the Mac's network address for ten minutes and prints the address
/// and code; open it from a phone or laptop on the same network.
@MainActor
final class ManualTrial: XCTestCase {
    func testServePage() async throws {
        guard ProcessInfo.processInfo.environment["IMPORT_SERVER_TRIAL"] == "1" else {
            throw XCTSkip("set IMPORT_SERVER_TRIAL=1 to serve the page by hand")
        }
        let session = ImportSession(appName: "Example App", deviceName: Host.current().localizedName ?? "Mac")
        session.start()
        await waitUntil("the session waits") { session.invitation != nil || session.state != .starting }
        guard let invitation = session.invitation else { return XCTFail("not started: \(session.state)") }
        print("Open \(invitation.address) and enter the code \(invitation.spacedCode), or open \(invitation.qrText)")
        let deadline = ContinuousClock.now + .seconds(600)
        var shown = invitation
        while ContinuousClock.now < deadline {
            if case .received(let candidate) = session.state {
                print("Received \"\(candidate.name)\": port \(candidate.serverPort) \(candidate.transportProtocol)")
                break
            }
            if let current = session.invitation, current != shown {
                shown = current
                print("New code \(current.spacedCode): \(current.qrText)")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        session.stop()
    }
}
#endif
