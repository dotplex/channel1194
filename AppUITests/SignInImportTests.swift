// Importing profiles that sign in with more than the certificate: the Review Profile rows
// before and after the page's second upload, the hint below them, Add Profile, and the
// first connects.

import XCTest

final class SignInImportTests: UITestCase {
    private var hint: XCUIElement { app.staticTexts["review.signInHint"] }
    private static let hintText = "Enter the sign-in details on your iPhone or computer now, or later on this Apple TV."

    /// Certificate with user name and password, details sent from the page and saved:
    /// the rows change in place, Connect goes straight to Connected, and the Profile screen
    /// and the Delete confirmation know the saved password.
    func testCertificateWithUserNameAndPasswordFromThePage() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.userNameAndPassword, name: "Home")
        XCTAssertEqual(sent.result.result, "accepted")
        XCTAssertEqual(sent.result.signIn, ImportSender.SignInNeeds(userName: true, password: true))

        waitForExistence(app.navigationBars["Add “Home”?"])
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate, user name and password")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Asked when you connect")
        XCTAssertFalse(app.staticTexts["review.code"].exists)
        waitForExistence(hint)
        XCTAssertEqual(hint.label, Self.hintText)
        waitForFocus(cell("review.add"))
        screenshot("review-sign-in-before-details")

        XCTAssertEqual(try sent.sendSignIn(userName: "jane", password: "secret").result, "accepted")
        waitForLabel(app.staticTexts["review.signIn"], "Certificate, and user name “jane”")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Saved")
        wait(hint, "exists == false")
        XCTAssertTrue(cell("review.add").hasFocus)
        screenshot("review-sign-in-after-details")

        press(.select)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        XCTAssertFalse(signInBar("Home").exists)
        press(.select)
        waitForStatus("Not Connected")

        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate, and user name “jane”")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Saved")
        XCTAssertFalse(app.staticTexts["profile.code"].exists)
        XCTAssertTrue(app.buttons["profile.signInDetails"].exists)
        screenshot("profile-sign-in")

        focus(cell("profile.delete"))
        press(.select)
        let alert = app.alerts["Delete “Home”?"]
        waitForExistence(alert)
        XCTAssertTrue(alert.staticTexts["The profile and its saved password are removed from this Apple TV."].exists)
        screenshot("profile-delete-confirmation-saved-password")
        press(.left, until: alert.buttons["Cancel"].firstMatch)
        press(.select)
        wait(alert, "exists == false")
    }

    /// User name and password without a certificate, entered later: added without details,
    /// Connect opens Sign In, Connect with an empty field moves the focus, typing both with
    /// Save Password on connects, and the next Connect asks nothing.
    func testWithoutCertificateEnteredLater() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.userNameAndPasswordWithoutCertificate, name: "Office")
        XCTAssertEqual(sent.result.signIn, ImportSender.SignInNeeds(userName: true, password: true))
        waitForExistence(app.navigationBars["Add “Office”?"])
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "User name and password")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Asked when you connect")
        waitForExistence(hint)
        screenshot("review-without-certificate")

        waitForFocus(cell("review.add"))
        press(.select)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))

        press(.select)
        waitForExistence(signInBar("Office"))
        XCTAssertFalse(app.staticTexts["signIn.reason"].exists)
        XCTAssertEqual(text(of: userNameField), "")
        XCTAssertEqual(passwordField.placeholderValue, "Password")
        XCTAssertEqual(savePasswordSwitch.value as? String, "1")
        XCTAssertFalse(keyPasswordField.exists)
        XCTAssertFalse(visibleCodeField.exists || hiddenCodeField.exists)
        waitForFocus(userNameField)
        screenshot("sign-in-user-name-and-password")

        // Connect with needed fields empty starts nothing and goes to the first of them.
        focus(signInConnect)
        press(.select)
        waitForFocus(userNameField)
        XCTAssertTrue(signInBar("Office").exists)

        enter("jane", into: userNameField)
        connectFromSignInExpectingFocus(on: passwordField)
        enter("secret", into: passwordField)
        screenshot("sign-in-filled")
        connectFromSignIn()
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Office")
        press(.select)
        waitForStatus("Not Connected")

        press(.select)
        waitForStatus("Connected")
        XCTAssertFalse(signInBar("Office").exists)
        press(.select)
        waitForStatus("Not Connected")

        openProfile("Office")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "User name “jane”")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Saved")
    }

    /// Connect with the password still empty moves the focus to it and stays.
    private func connectFromSignInExpectingFocus(on field: XCUIElement, file: StaticString = #filePath,
                                                 line: UInt = #line) {
        focus(signInConnect, file: file, line: line)
        press(.select)
        waitForFocus(field, file: file, line: line)
    }

    /// A static challenge: the Code row, details sent from the page; then asked at every
    /// connect with the saved password shown as "Saved", a wrong code with its sentence and
    /// reason line, and the Settings sentence for a profile that asks each time.
    func testStaticChallenge() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.staticChallenge, name: "Home")
        XCTAssertEqual(sent.result.signIn, ImportSender.SignInNeeds(userName: true, password: true, staticChallenge: true))
        waitForExistence(app.navigationBars["Add “Home”?"])
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate, user name and password")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Asked when you connect")
        XCTAssertEqual(app.staticTexts["review.code"].label, "Asked at each connect")
        waitForExistence(hint)
        screenshot("review-static-challenge-before-details")

        XCTAssertEqual(try sent.sendSignIn(userName: "jane", password: "secret").result, "accepted")
        waitForLabel(app.staticTexts["review.signIn"], "Certificate, and user name “jane”")
        XCTAssertEqual(app.staticTexts["review.password"].label, "Saved")
        XCTAssertEqual(app.staticTexts["review.code"].label, "Asked at each connect")
        wait(hint, "exists == false")
        screenshot("review-static-challenge-after-details")

        waitForFocus(cell("review.add"))
        press(.select)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))

        // Asked although the password is saved: only the code needs a value.
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(text(of: userNameField), "jane")
        XCTAssertEqual(passwordField.placeholderValue, "Saved")
        XCTAssertTrue(app.staticTexts["Enter your PIN"].exists)
        waitForFocus(visibleCodeField)
        screenshot("sign-in-static-challenge")
        enter("123456", into: visibleCodeField)
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        // The code is never kept.
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(text(of: visibleCodeField), "")
        waitForFocus(visibleCodeField)
        enter("000000", into: visibleCodeField)
        connectFromSignIn()
        let failure = app.staticTexts["status.failure"]
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The server rejected the user name, password or code.")
        waitForStatus("Not Connected")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        screenshot("main-wrong-code")

        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(app.staticTexts["signIn.reason"].label, "The server rejected the user name, password or code.")
        waitForFocus(visibleCodeField)
        screenshot("sign-in-wrong-code")
        enter("123456", into: visibleCodeField)
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        focus(cell("main.settings"))
        press(.select)
        waitForExistence(app.navigationBars["Settings"])
        let onDemand = app.switches["settings.onDemand"]
        waitForFocus(cell("settings.onDemand"))
        XCTAssertFalse(app.staticTexts["settings.onDemandNote"].exists)
        press(.select)
        wait(onDemand, "value == '1'")
        let note = app.staticTexts["settings.onDemandNote"]
        waitForExistence(note)
        XCTAssertEqual(note.label, "Not used with “Home”, which asks for sign-in details each time it connects.")
        screenshot("settings-on-demand-not-used")
        press(.select)
        wait(onDemand, "value == '0'")
        wait(note, "exists == false")
    }

    /// A password on the private key: the Key Password row, the password sent from the page,
    /// and a connect that asks nothing.
    func testPrivateKeyPassword() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.privateKeyPassword, name: "Home")
        XCTAssertEqual(sent.result.signIn, ImportSender.SignInNeeds(keyPassword: true))
        waitForExistence(app.navigationBars["Add “Home”?"])
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate")
        XCTAssertTrue(app.staticTexts["Key Password"].exists)
        XCTAssertEqual(app.staticTexts["review.password"].label, "Asked when you connect")
        waitForExistence(hint)
        screenshot("review-key-password-before-details")

        XCTAssertEqual(try sent.sendSignIn(keyPassword: "secret").result, "accepted")
        waitForLabel(app.staticTexts["review.password"], "Saved")
        wait(hint, "exists == false")
        screenshot("review-key-password-after-details")

        waitForFocus(cell("review.add"))
        press(.select)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        XCTAssertFalse(signInBar("Home").exists)
        press(.select)
        waitForStatus("Not Connected")

        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Saved")
        XCTAssertTrue(app.staticTexts["Key Password"].exists)
        screenshot("profile-key-password")
    }
}
