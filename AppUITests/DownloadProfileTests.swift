// The Add OpenVPN Profile page and Download Profile: the options, the whole way of a
// download from Main to the added profile, Review Profile after a download, every failure
// sentence, an empty field, and a download under way with its cancellation. Downloads go to
// the test mode's stand-in for the network, which answers by address (see the top of
// App/TestMode.swift); no test reaches the network.

import XCTest

final class AddOptionsTests: UITestCase {
    /// Both rows with their explanations, the focus on the first, and Back to Main. Each row
    /// opens its screen, and Back there returns to the page with the focus on that row.
    func testOptionsPage() {
        launch(profiles: [])
        waitForStatus("No Profile Yet")
        openAddOptions()
        XCTAssertEqual(app.staticTexts["addOptions.hint"].label, "Choose how your .ovpn file gets to this Apple TV.")
        XCTAssertEqual(app.buttons["addOptions.send"].label, Self.sendTitle)
        XCTAssertEqual(app.buttons["addOptions.download"].label, "Download from Web Address")
        XCTAssertEqual(app.staticTexts["addOptions.sendExplanation"].label,
                       "Scan a code and choose the file on a device in the same network.")
        XCTAssertEqual(app.staticTexts["addOptions.downloadExplanation"].label,
                       "Type the address of the file on this Apple TV.")
        // No Cancel row: Back leaves.
        XCTAssertEqual(app.cells.count, 2)
        screenshot("add-options")

        press(.select)
        waitForExistence(sendBar)
        waitForExistence(codeText)
        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.send"))

        press(.down, until: cell("addOptions.download"))
        press(.select)
        waitForExistence(downloadBar)
        waitForFocus(downloadField)
        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.download"))

        press(.menu)
        waitForStatus("No Profile Yet")
        waitForFocus(cell("main.addProfile"))
    }
}

final class DownloadProfileTests: UITestCase {
    private var hint: XCUIElement { app.staticTexts["download.hint"] }
    private var progress: XCUIElement { app.staticTexts["download.progress"] }

    /// From Main to the added profile with the remote, for a profile that signs in by
    /// certificate: the empty screen, the typed address, Review Profile, Add Profile, and
    /// Main with the new profile, which is the only one, so the focus is on Connect.
    func testDownloadCertificateProfile() {
        launch(profiles: [])
        waitForStatus("No Profile Yet")
        openDownloadProfile()
        XCTAssertEqual(typedAddress, "")
        XCTAssertEqual(downloadField.placeholderValue, "example.com/home.ovpn")
        XCTAssertTrue(app.staticTexts["Web Address"].exists)
        XCTAssertEqual(hint.label,
                       "Enter the web address of your .ovpn file. Only HTTPS addresses work; you can leave out “https://”.")
        XCTAssertTrue(app.buttons["download.download"].exists)
        XCTAssertTrue(app.buttons["download.cancel"].exists)
        XCTAssertFalse(downloadFailure.exists)
        screenshot("download-empty")

        typeAddress("example.com/home.ovpn")
        waitForFocus(downloadButton)
        wait(downloadField, NSPredicate(format: "value == %@", "example.com/home.ovpn"))
        screenshot("download-typed")
        press(.select)

        waitForExistence(app.navigationBars["Add “home”?"])
        XCTAssertEqual(app.staticTexts["review.server"].label, "vpn.example.net")
        XCTAssertEqual(app.staticTexts["review.port"].label, "1194, UDP")
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate")
        XCTAssertFalse(app.staticTexts["review.password"].exists)
        XCTAssertFalse(app.staticTexts["review.signInHint"].exists)
        XCTAssertTrue(app.buttons["review.cancel"].exists)
        waitForFocus(cell("review.add"))
        screenshot("download-review")

        press(.select)
        waitForExistence(primaryAction)
        waitForStatus("Not Connected")
        wait(app.buttons["main.profile.home"], "selected == true")
        waitForFocus(cell("main.primaryAction"))
        XCTAssertEqual(app.staticTexts["detail.server"].label, "vpn.example.net")
    }

    /// The same way for a profile that signs in by user name and password without a
    /// certificate, after a profile already present: Review Profile names what Connect will
    /// ask for and has no line about the iPhone or computer; Main puts the focus on the new
    /// row; Connect opens Sign In, which connects against the stand-in.
    func testDownloadUserNameAndPasswordProfileAndSignIn() {
        launch(profiles: ["Home@home.example"])
        waitForFocus(cell("main.primaryAction"))
        openDownloadProfile()
        download("example.com/office.ovpn")

        waitForExistence(app.navigationBars["Add “office”?"])
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "User name and password")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Asked when you connect")
        XCTAssertFalse(app.staticTexts["review.certificate"].exists)
        XCTAssertFalse(app.staticTexts["review.signInHint"].exists)
        waitForFocus(cell("review.add"))
        press(.select)

        waitForExistence(primaryAction)
        waitForFocus(cell("main.profile.office"))
        openProfile("office")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "User name and password")
        press(.select)
        waitForExistence(signInBar("office"))
        waitForFocus(userNameField)
        enter("jane", into: userNameField)
        enter("secret", into: passwordField)
        connectFromSignIn()
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "office")
        press(.select)
        waitForStatus("Not Connected")
    }

    /// A redirect leads to the profile, named after the address it was found at. Cancel on
    /// Review Profile, and Back there, each return to the field with the address in it and
    /// the focus on the field; nothing is stored.
    func testCancelAndBackOnReview() {
        launch(profiles: [])
        openDownloadProfile()
        let address = "example.com/get?profile=travel"
        download(address)
        waitForExistence(app.navigationBars["Add “travel”?"])
        waitForFocus(cell("review.add"))
        press(.down, until: cell("review.cancel"))
        press(.select)
        waitForExistence(downloadBar)
        waitForFocus(downloadField)
        XCTAssertEqual(typedAddress, address)
        XCTAssertFalse(downloadFailure.exists)
        XCTAssertTrue(hint.exists)

        press(.down, until: downloadButton)
        press(.select)
        waitForExistence(app.navigationBars["Add “travel”?"])
        waitForFocus(cell("review.add"))
        press(.menu)
        waitForExistence(downloadBar)
        waitForFocus(downloadField)
        XCTAssertEqual(typedAddress, address)

        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.download"))
        press(.menu)
        waitForStatus("No Profile Yet")
        XCTAssertFalse(primaryAction.exists)
    }

    /// Download with an empty field starts nothing and moves the focus to the field.
    func testDownloadWithEmptyField() {
        launch(profiles: [])
        openDownloadProfile()
        press(.down, until: downloadButton)
        press(.select)
        waitForFocus(downloadField)
        XCTAssertTrue(hint.exists)
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(downloadFailure.exists)
        XCTAssertTrue(downloadBar.exists)
    }

    /// Each failure of the transfer, with its sentence. The field keeps the address.
    func testTransferFailures() {
        launch(profiles: [])
        openDownloadProfile()
        checkFailures([
            ("my home.ovpn", "This is not a web address. Enter one such as example.com/home.ovpn."),
            ("http://example.com/home.ovpn", "Only addresses that start with “https://” can be used."),
            ("example.com/insecure", "Only addresses that start with “https://” can be used."),
            ("example.com/offline.ovpn", "This Apple TV has no network connection."),
            ("example.com/silent.ovpn",
             "No answer from this address. Check the address and the network connection of this Apple TV."),
            ("example.com/unverified.ovpn", "The server at this address could not be verified. Nothing was downloaded."),
            ("example.com/missing.ovpn", "The server answered with error 404. Check the address."),
            ("example.com/large.ovpn", "The file at this address is too large to be a profile."),
            ("example.com/loop",
             "There is no profile at this address. The address must lead to the .ovpn file itself."),
        ], screenshotAfter: "example.com/silent.ovpn")
    }

    /// Each profile the check refuses, in the words of the import page.
    func testRefusedProfiles() throws {
        let given = [
            TestProfiles.make(["auth-user-pass"], certificate: false),
            TestKeyMaterial.profile(extra: ["topology subnet"]),
            TestKeyMaterial.profile(extra: ["topology subnet", "verify-hash AB:CD:EF"]),
            TestProfiles.with(certificate: TestCertificates.expired),
        ]
        launch(profiles: [], arguments: given.flatMap { ["--test-download-profile", Data($0.utf8).base64EncodedString()] })
        openDownloadProfile()
        let expiry = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-02-22T12:00:00Z"))
        checkFailures([
            ("example.com/page.html",
             "There is no profile at this address. The address must lead to the .ovpn file itself."),
            ("example.com/separate.ovpn",
             "This profile refers to separate files: ca.crt, client.key. Use a profile that contains its certificates and keys."),
            ("example.com/given-1.ovpn", "This profile has no client certificate and key of its own."),
            ("example.com/given-2.ovpn", "This profile has a line that this app cannot use: topology."),
            ("example.com/given-3.ovpn", "This profile has lines that this app cannot use: topology, verify-hash."),
            ("example.com/given-4.ovpn",
             "The certificate in this profile expired on \(expiry.formatted(.dateTime.day().month(.wide).year())). Ask for a new profile."),
        ])
    }

    /// Types each address in turn into the field, replacing the one before, downloads it and
    /// checks the sentence; the field keeps the address. Takes a screenshot after the
    /// address `screenshotAfter`.
    private func checkFailures(_ cases: [(address: String, sentence: String)], screenshotAfter: String? = nil,
                               file: StaticString = #filePath, line: UInt = #line) {
        for (address, sentence) in cases {
            replaceAddress(with: address, file: file, line: line)
            waitForFocus(downloadButton, file: file, line: line)
            press(.select)
            wait(downloadFailure, NSPredicate(format: "label == %@", sentence), file: file, line: line)
            XCTAssertEqual(typedAddress, address, file: file, line: line)
            XCTAssertFalse(hint.exists, file: file, line: line)
            XCTAssertTrue(downloadBar.exists, file: file, line: line)
            waitForFocus(downloadButton, file: file, line: line)
            if address == screenshotAfter { screenshot("download-failed") }
        }
    }

    /// Replaces the text in the address field with `address`, with the keyboard.
    private func replaceAddress(with address: String, file: StaticString = #filePath, line: UInt = #line) {
        typeAddress(address, deleting: typedAddress.count, file: file, line: line)
    }

    /// A slow answer: the screen shows the download under way, and Download stays in place
    /// with the focus and does nothing. The next Download after a failure clears it. Cancel
    /// and Back end the download and return to the Add OpenVPN Profile page; nothing
    /// arrives later. Leaving the foreground ends a download too.
    func testDownloadingAndCancelling() {
        launch(profiles: [], arguments: ["--test-download-delay", "60000"])
        openDownloadProfile()
        download("example.com/missing.ovpn")
        waitForExistence(downloadFailure)

        replaceAddress(with: "example.com/slow.ovpn")
        waitForFocus(downloadButton)
        press(.select)
        waitForExistence(progress)
        XCTAssertEqual(progress.label, "Downloading…")
        XCTAssertFalse(downloadFailure.exists)
        XCTAssertFalse(hint.exists)
        XCTAssertEqual(app.buttons["download.download"].label, "Download")
        screenshot("download-downloading")
        // Download has no effect while the download runs, and keeps the focus.
        press(.select)
        XCTAssertTrue(downloadButton.waitForFocus(timeout: 2))
        XCTAssertTrue(progress.exists)
        XCTAssertTrue(downloadBar.exists)

        press(.down, until: cell("download.cancel"))
        press(.select)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.download"))

        // Back while downloading.
        press(.select)
        waitForExistence(downloadBar)
        waitForFocus(downloadField)
        XCTAssertEqual(typedAddress, "")
        download("example.com/slow.ovpn")
        waitForExistence(progress)
        press(.menu)
        waitForExistence(addOptionsBar)
        waitForFocus(cell("addOptions.download"))

        // Leaving the foreground.
        press(.select)
        waitForExistence(downloadBar)
        download("example.com/slow.ovpn")
        waitForExistence(progress)
        remote.press(.home)
        wait(app, NSPredicate(format: "state == %d", XCUIApplication.State.runningBackground.rawValue))
        app.activate()
        wait(app, NSPredicate(format: "state == %d", XCUIApplication.State.runningForeground.rawValue))
        waitForExistence(hint)
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(downloadFailure.exists)
        XCTAssertEqual(typedAddress, "example.com/slow.ovpn")
        XCTAssertTrue(downloadBar.exists)
    }
}
