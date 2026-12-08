// Send from iPhone or Computer and its Review Profile: the test process plays the phone or
// laptop, reading the address and the code from the screen and sending profiles to the
// app's page.

import XCTest

final class AddProfileTests: UITestCase {
    // MARK: - Steps

    /// Waits until the code on screen is no longer `code`.
    func waitForNewCode(replacing code: String, file: StaticString = #filePath, line: UInt = #line) {
        wait(codeText, NSPredicate(format: "exists == true AND label != %@", spaced(code)), file: file, line: line)
    }

    func spaced(_ code: String) -> String {
        "\(code.prefix(3)) \(code.dropFirst(3))"
    }

    /// Another six-digit code than `code`.
    func otherCode(than code: String) -> String {
        String(format: "%06d", ((Int(code) ?? 0) + 1) % 1_000_000)
    }

    // MARK: - Tests

    /// The whole way with the remote: first launch → Add OpenVPN Profile → Send from iPhone
    /// or Computer → a profile arrives →
    /// Review Profile → Add Profile → Main with the profile → Connect → Disconnect →
    /// Delete Profile → the first-launch form again.
    func testImportConnectAndDelete() throws {
        launch(profiles: [])
        waitForStatus("No Profile Yet")
        let sender = try openSendProfile()
        XCTAssertTrue(addressText.label.hasPrefix("http://127.0.0.1:"), addressText.label)
        XCTAssertNotNil(codeText.label.range(of: #"^[0-9]{3} [0-9]{3}$"#, options: .regularExpression), codeText.label)
        XCTAssertTrue(app.images["addProfile.qrCode"].exists)
        XCTAssertTrue(app.staticTexts["Waiting for a profile…"].exists)
        waitForFocus(cell("addProfile.cancel"))
        screenshot("add-profile")

        let result = try sendWithShownCode(sender, typedName: "Home")
        XCTAssertEqual(result.status, 200)
        XCTAssertEqual(result.result, "accepted")

        waitForExistence(app.navigationBars["Add “Home”?"])
        XCTAssertEqual(app.staticTexts["review.server"].label, "vpn.example.net")
        XCTAssertEqual(app.staticTexts["review.port"].label, "1194, UDP")
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate")
        // The placeholder certificate has no dates to show.
        XCTAssertFalse(app.staticTexts["review.certificate"].exists)
        XCTAssertTrue(app.buttons["review.cancel"].exists)
        waitForFocus(cell("review.add"))
        screenshot("review-profile")

        press(.select)
        waitForExistence(primaryAction)
        waitForStatus("Not Connected")
        wait(app.buttons["main.profile.Home"], "selected == true")
        waitForFocus(cell("main.primaryAction"))
        XCTAssertEqual(app.staticTexts["detail.server"].label, "vpn.example.net")

        press(.select)
        waitForStatus("Connected")
        waitForLabel(primaryAction, "Disconnect")
        press(.select)
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")

        press(.down, until: cell("main.profile.Home"))
        press(.select)
        waitForExistence(app.navigationBars["Home"])
        XCTAssertEqual(app.staticTexts["profile.server"].label, "vpn.example.net")
        press(.down, until: cell("profile.delete"))
        press(.select)
        let alert = app.alerts["Delete “Home”?"]
        waitForExistence(alert)
        press(.right, until: alert.buttons["Delete"].firstMatch)
        press(.select)
        waitForStatus("No Profile Yet")
        waitForFocus(cell("main.addProfile"))
    }

    /// With profiles present: "Add Profile…" → a profile arrives → Add Profile on Review
    /// Profile → Main, with the focus on the new profile's row, where it stays. The list is
    /// sorted by the date added, so the new row stands last, above "Add Profile…".
    func testAddWithProfilesFocusesNewProfile() throws {
        launch()
        waitForFocus(cell("main.primaryAction"))
        let sent = try sendProfile(TestProfiles.good, name: "Alpha")
        XCTAssertEqual(sent.result.result, "accepted")
        waitForExistence(app.navigationBars["Add “Alpha”?"])
        waitForFocus(cell("review.add"))
        press(.select)

        waitForExistence(primaryAction)
        let row = cell("main.profile.Alpha")
        waitForFocus(row)
        // The focus must not go back to "Add Profile…" once the transition has ended.
        let lost = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == false"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [lost], timeout: 2), .timedOut, "The focus left the new profile's row")
        XCTAssertTrue(row.hasFocus)
        XCTAssertFalse(cell("main.addProfile").hasFocus)
        screenshot("main-after-add")
    }

    /// A profile that refers to separate files is refused with that reason; the screen keeps
    /// waiting with the same code, and a good profile is accepted afterwards.
    func testRefusedUploadThenGoodOne() throws {
        launch(profiles: [])
        let sender = try openSendProfile()
        let code = shownCode

        let refused = try sendWithShownCode(sender, TestProfiles.separateFiles)
        XCTAssertEqual(refused.status, 200)
        XCTAssertEqual(refused.result, "refused")
        XCTAssertEqual(refused.reason, "refers-to-files")
        XCTAssertEqual(refused.answer?["files"] as? [String], ["ca.crt", "client.crt", "client.key"])
        XCTAssertEqual(shownCode, code)
        XCTAssertTrue(sendBar.exists)
        XCTAssertTrue(cell("addProfile.cancel").hasFocus)

        let accepted = try sendWithShownCode(sender, typedName: "Home")
        XCTAssertEqual(accepted.result, "accepted")
        waitForExistence(app.navigationBars["Add “Home”?"])
    }

    /// Wrong codes are answered as wrong; the fifth replaces the code, and the old code no
    /// longer works with the new key, nor the old key at all.
    func testWrongCodes() throws {
        launch(profiles: [])
        let sender = try openSendProfile()
        let code = shownCode
        let oldKey = try XCTUnwrap(sender.fetchPublicKey())
        let wrong = otherCode(than: code)

        for attempt in 1...4 {
            let result = try sender.send(TestProfiles.good, code: wrong, publicKey: oldKey)
            XCTAssertEqual(result.status, 403, "attempt \(attempt)")
            XCTAssertEqual(result.error, "wrong-code", "attempt \(attempt)")
            XCTAssertEqual(shownCode, code)
        }
        let fifth = try sender.send(TestProfiles.good, code: wrong, publicKey: oldKey)
        XCTAssertEqual(fifth.status, 410)
        XCTAssertEqual(fifth.error, "code-expired")

        waitForNewCode(replacing: code)
        XCTAssertTrue(sendBar.exists)
        let newKey = try XCTUnwrap(sender.fetchPublicKey())
        XCTAssertNotEqual(newKey, oldKey)
        // After a code was given up to wrong ones, the page takes no upload for a pause,
        // 2 seconds the first time. The pause itself is tested in the package.
        Thread.sleep(forTimeInterval: 2.5)
        let oldCodeNewKey = try sender.send(TestProfiles.good, code: code, publicKey: newKey)
        XCTAssertEqual(oldCodeNewKey.status, 403)
        XCTAssertEqual(oldCodeNewKey.error, "wrong-code")
        let oldCodeOldKey = try sender.send(TestProfiles.good, code: code, publicKey: oldKey)
        XCTAssertEqual(oldCodeOldKey.status, 410)
        XCTAssertEqual(oldCodeOldKey.error, "code-expired")
        XCTAssertTrue(sendBar.exists)
    }

    /// Cancel on Review Profile, and Back there, each return to Send from iPhone or Computer
    /// with a new code; nothing is stored. Back there returns to the Add OpenVPN Profile
    /// page.
    func testCancelAndBackOnReview() throws {
        launch(profiles: [])
        let sender = try openSendProfile()
        let firstCode = shownCode
        XCTAssertEqual(try sendWithShownCode(sender, typedName: "Office").result, "accepted")
        waitForExistence(app.navigationBars["Add “Office”?"])
        waitForFocus(cell("review.add"))
        press(.down, until: cell("review.cancel"))
        press(.select)
        waitForExistence(sendBar)
        waitForNewCode(replacing: firstCode)
        waitForFocus(cell("addProfile.cancel"))

        let secondCode = shownCode
        XCTAssertEqual(try sendWithShownCode(sender, typedName: "Office").result, "accepted")
        waitForExistence(app.navigationBars["Add “Office”?"])
        waitForFocus(cell("review.add"))
        press(.menu)
        waitForExistence(sendBar)
        waitForNewCode(replacing: secondCode)
        waitForFocus(cell("addProfile.cancel"))

        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.send"))
        press(.menu)
        waitForStatus("No Profile Yet")
        XCTAssertFalse(primaryAction.exists)
        waitForFocus(cell("main.addProfile"))
    }

    /// Leaving Send from iPhone or Computer, with Cancel or with Back, closes the page and
    /// returns to the Add OpenVPN Profile page.
    func testLeavingClosesThePage() throws {
        launch(profiles: [])
        let first = try openSendProfile()
        XCTAssertTrue(first.canConnect())
        waitForFocus(cell("addProfile.cancel"))
        press(.select)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.send"))
        waitUntilClosed(first)

        let second = try openSendProfile()
        XCTAssertTrue(second.canConnect())
        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.send"))
        waitUntilClosed(second)
    }

    private func waitUntilClosed(_ sender: ImportSender, file: StaticString = #filePath, line: UInt = #line) {
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !sender.canConnect() }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [closed], timeout: 10), .completed,
                       "The page still answers on port \(sender.port)", file: file, line: line)
    }

    /// Once a profile was received, a second upload is answered "already received" and the
    /// screen keeps the first profile.
    func testSecondUploadAfterReceived() throws {
        launch(profiles: [])
        let sender = try openSendProfile()
        let code = shownCode
        let key = try XCTUnwrap(sender.fetchPublicKey())
        XCTAssertEqual(try sender.send(TestProfiles.good, typedName: "Home", code: code, publicKey: key).result, "accepted")
        waitForExistence(app.navigationBars["Add “Home”?"])

        XCTAssertNil(try sender.fetchPublicKey())
        let second = try sender.send(TestProfiles.good, typedName: "Other", code: code, publicKey: key)
        XCTAssertEqual(second.status, 409)
        XCTAssertEqual(second.error, "already-received")
        XCTAssertTrue(app.navigationBars["Add “Home”?"].exists)
    }

    /// No network address: the sentence and Try Again. Back and Cancel return to the Add
    /// OpenVPN Profile page; Try Again starts the page, which then waits for a profile.
    func testNoNetworkAddress() throws {
        try checkFailedState(argument: "--test-import-no-address",
                             sentence: "This Apple TV has no network connection.",
                             screenshotName: "add-profile-no-address")
    }

    /// A listener that cannot start: as without an address, with its own sentence.
    func testListenerCannotStart() throws {
        try checkFailedState(argument: "--test-import-cannot-listen",
                             sentence: "The page for adding a profile could not be started.",
                             screenshotName: "add-profile-cannot-listen")
    }

    /// Each Send from iPhone or Computer screen of this launch fails once at first, as the
    /// test mode defines.
    private func checkFailedState(argument: String, sentence: String, screenshotName: String,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        launch(profiles: [], arguments: [argument])
        openAddOptions(file: file, line: line)
        openFailedAddProfile(sentence, file: file, line: line)
        screenshot(screenshotName)
        press(.menu)
        waitForExistence(addOptionsBar, file: file, line: line)
        waitForFocus(cell("addOptions.send"), file: file, line: line)

        openFailedAddProfile(sentence, file: file, line: line)
        press(.down, until: cell("addProfile.cancel"), file: file, line: line)
        press(.select)
        waitForExistence(addOptionsBar, file: file, line: line)
        waitForFocus(cell("addOptions.send"), file: file, line: line)

        openFailedAddProfile(sentence, file: file, line: line)
        press(.select)
        waitForExistence(codeText, file: file, line: line)
        XCTAssertFalse(app.staticTexts["addProfile.failure"].exists, file: file, line: line)
        XCTAssertFalse(app.buttons["addProfile.tryAgain"].exists, file: file, line: line)
        XCTAssertTrue(addressText.label.hasPrefix("http://127.0.0.1:"), addressText.label, file: file, line: line)
        let sender = try XCTUnwrap(ImportSender(address: addressText.label), file: file, line: line)
        XCTAssertTrue(sender.canConnect(), file: file, line: line)
        waitForFocus(cell("addProfile.cancel"), file: file, line: line)
        press(.select)
        waitForFocus(cell("addOptions.send"), file: file, line: line)
        press(.menu)
        waitForStatus("No Profile Yet", file: file, line: line)
        waitForFocus(cell("main.addProfile"), file: file, line: line)
    }

    /// From the Add OpenVPN Profile page to a Send from iPhone or Computer screen that shows
    /// `sentence`, with focus on Try Again.
    private func openFailedAddProfile(_ sentence: String, file: StaticString, line: UInt) {
        waitForFocus(cell("addOptions.send"), file: file, line: line)
        press(.select)
        waitForExistence(sendBar, file: file, line: line)
        let failure = app.staticTexts["addProfile.failure"]
        waitForExistence(failure, file: file, line: line)
        XCTAssertEqual(failure.label, sentence, file: file, line: line)
        XCTAssertFalse(codeText.exists, file: file, line: line)
        XCTAssertTrue(app.buttons["addProfile.cancel"].exists, file: file, line: line)
        waitForFocus(cell("addProfile.tryAgain"), file: file, line: line)
    }

    /// When storing fails, Review Profile stays and says so; the next attempt stores it.
    func testAddFailureStaysOnReview() throws {
        launch(profiles: [], arguments: ["--test-fail-save"])
        let sender = try openSendProfile()
        XCTAssertEqual(try sendWithShownCode(sender, typedName: "Home").result, "accepted")
        waitForExistence(app.navigationBars["Add “Home”?"])
        waitForFocus(cell("review.add"))
        press(.select)
        let failure = app.staticTexts["review.failure"]
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The profile could not be added to this Apple TV.")
        XCTAssertTrue(app.navigationBars["Add “Home”?"].exists)
        waitForFocus(cell("review.add"))
        screenshot("review-profile-failed")

        press(.select)
        waitForExistence(primaryAction)
        waitForExistence(app.buttons["main.profile.Home"])
    }
}
