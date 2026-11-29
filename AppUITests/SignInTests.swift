// The Sign In screen and what leads to it: Connect on Main and on the Profile screen,
// Sign-In Details, rejected sign-ins, Save Password, a fixed user name, the Settings
// sentences, and a start from outside the app without sign-in values. The profiles are
// seeded by the test mode with each way of signing in (see the top of App/TestMode.swift).

import XCTest

final class SignInTests: UITestCase {
    private var failure: XCUIElement { app.staticTexts["status.failure"] }
    private var reason: XCUIElement { app.staticTexts["signIn.reason"] }

    /// Save Password off: the next Connect asks for the password again, with the user name
    /// filled in and the switch off. Back on Sign In connects nothing.
    func testSavePasswordOffAndBack() {
        launch(profiles: ["Home@home.example/password"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForExistence(signInBar("Home"))
        waitForFocus(userNameField)
        enter("jane", into: userNameField)
        enter("secret", into: passwordField)
        focus(cell("signIn.savePassword"))
        press(.select)
        wait(savePasswordSwitch, "value == '0'")
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(text(of: userNameField), "jane")
        XCTAssertEqual(passwordField.placeholderValue, "Password")
        XCTAssertEqual(savePasswordSwitch.value as? String, "0")
        waitForFocus(passwordField)
        screenshot("sign-in-password-not-saved")

        press(.menu)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))
        // Nothing starts.
        sleep(1)
        XCTAssertEqual(statusTitle.label, "Not Connected")
        XCTAssertFalse(failure.exists)

        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate, and user name “jane”")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Asked when you connect")
    }

    /// A profile that does not allow saving: no switch, and asked at every connect.
    func testSavingNotAllowed() {
        launch(profiles: ["Home@home.example/no-save/user"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(text(of: userNameField), "jane")
        XCTAssertFalse(savePasswordSwitch.exists)
        waitForFocus(passwordField)
        screenshot("sign-in-saving-not-allowed")
        enter("secret", into: passwordField)
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(passwordField.placeholderValue, "Password")
        waitForFocus(passwordField)
        press(.menu)
        waitForFocus(cell("main.primaryAction"))

        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Asked at each connect")
        screenshot("profile-saving-not-allowed")
    }

    /// A user name fixed by the profile is shown as text, not as a field.
    func testFixedUserName() {
        launch(profiles: ["Home@home.example/fixed-user"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(app.staticTexts["signIn.fixedUserName"].label, "alice")
        XCTAssertFalse(userNameField.exists)
        waitForFocus(passwordField)
        screenshot("sign-in-fixed-user-name")
        enter("secret", into: passwordField)
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate, and user name “alice”")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Saved")
    }

    /// A wrong password and a wrong key password: the status sentence with the focus on the
    /// main button, Connect opens Sign In with the reason line, and the right password
    /// connects. Connect on the Profile screen opens Sign In when the profile needs it.
    func testWrongPasswordAndWrongKeyPassword() {
        launch(profiles: ["Home@home.example/password/user", "Key@key.example/key-password"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForExistence(signInBar("Home"))
        waitForFocus(passwordField)
        enter("wrong", into: passwordField)
        connectFromSignIn()
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The server rejected the user name or password.")
        waitForStatus("Not Connected")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        screenshot("main-wrong-password")

        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(reason.label, "The server rejected the user name or password.")
        // Save Password started off, since only the user name was kept: nothing is saved.
        XCTAssertEqual(text(of: userNameField), "jane")
        XCTAssertEqual(passwordField.placeholderValue, "Password")
        waitForFocus(passwordField)
        screenshot("sign-in-wrong-password")
        enter("secret", into: passwordField)
        connectFromSignIn()
        waitForStatus("Connected")
        XCTAssertFalse(failure.exists)
        press(.select)
        waitForStatus("Not Connected")

        openProfile("Key")
        press(.select)
        waitForExistence(signInBar("Key"))
        XCTAssertFalse(userNameField.exists)
        XCTAssertFalse(passwordField.exists)
        waitForFocus(keyPasswordField)
        screenshot("sign-in-key-password")
        enter("wrong", into: keyPasswordField)
        connectFromSignIn()
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The password for the private key is wrong.")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Key")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        screenshot("main-wrong-key-password")

        press(.select)
        waitForExistence(signInBar("Key"))
        XCTAssertEqual(reason.label, "The password for the private key is wrong.")
        XCTAssertEqual(keyPasswordField.placeholderValue, "Private Key Password")
        waitForFocus(keyPasswordField)
        screenshot("sign-in-wrong-key-password")
        enter("secret", into: keyPasswordField)
        connectFromSignIn()
        waitForStatus("Connected")
    }

    /// Connect On Demand with a profile whose sign-in details are not saved: the sentence
    /// below the switch says so, and goes once a connect has saved them; the switch stays on.
    func testOnDemandUntilSignInDetailsSaved() {
        launch(profiles: ["Home@home.example/password"])
        waitForFocus(cell("main.primaryAction"))
        focus(cell("main.settings"))
        press(.select)
        waitForExistence(app.navigationBars["Settings"])
        let onDemand = app.switches["settings.onDemand"]
        let note = app.staticTexts["settings.onDemandNote"]
        waitForFocus(cell("settings.onDemand"))
        XCTAssertFalse(note.exists)
        press(.select)
        wait(onDemand, "value == '1'")
        waitForExistence(note)
        XCTAssertEqual(note.label, "Not used with “Home” until its sign-in details are saved.")
        screenshot("settings-on-demand-until-saved")
        press(.menu)
        waitForExistence(primaryAction)

        focus(cell("main.primaryAction"))
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(savePasswordSwitch.value as? String, "1")
        enter("jane", into: userNameField)
        enter("secret", into: passwordField)
        connectFromSignIn()
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        focus(cell("main.settings"))
        press(.select)
        waitForExistence(app.navigationBars["Settings"])
        waitForFocus(cell("settings.onDemand"))
        XCTAssertEqual(onDemand.value as? String, "1")
        wait(note, "exists == false")
    }

    /// A start from outside the app (tvOS Settings, Connect On Demand) brings no sign-in
    /// values: with the password not saved the session ends with the sentence for it, and
    /// the next Connect opens Sign In. The test mode starts the session (see
    /// App/TestMode.swift).
    func testStartFromOutsideWithSignInDetailsMissing() {
        launch(profiles: ["Home@home.example/password"], arguments: ["--test-start-outside-after", "1500"])
        waitForFocus(cell("main.primaryAction"))
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "Sign-in details are missing. Select Connect to enter them.")
        waitForStatus("Not Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Home")
        waitForFocus(cell("main.primaryAction"))
        screenshot("main-sign-in-details-missing")

        press(.select)
        waitForExistence(signInBar("Home"))
        waitForFocus(userNameField)
    }

    /// The same start with the sign-in details saved connects, and the app asks nothing.
    func testStartFromOutsideWithSignInDetailsSaved() {
        launch(profiles: ["Home@home.example/password/saved"], arguments: ["--test-start-outside-after", "1500"])
        waitForFocus(cell("main.primaryAction"))
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Home")
        XCTAssertFalse(failure.exists)
        XCTAssertFalse(signInBar("Home").exists)
        waitForLabel(primaryAction, "Disconnect")
    }

    /// The rows and the Sign-In Details row for each kind of profile, Sign In from there,
    /// a hidden code, and the Settings sentence, absent for a certificate profile.
    func testSignInDetailsRowsAndSettings() {
        launch(profiles: ["Cert@cert.example", "Home@home.example/password/saved",
                          "Code@code.example/hidden-code/saved", "Both@both.example/both-passwords",
                          "Inside@inside.example/in-profile"])
        waitForFocus(cell("main.primaryAction"))

        // The certificate profile is the one used last: Connect On Demand is in use.
        focus(cell("main.settings"))
        press(.select)
        waitForFocus(cell("settings.onDemand"))
        press(.select)
        wait(app.switches["settings.onDemand"], "value == '1'")
        sleep(1)
        XCTAssertFalse(app.staticTexts["settings.onDemandNote"].exists)
        press(.menu)
        waitForExistence(primaryAction)

        openProfile("Cert")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate")
        XCTAssertFalse(app.staticTexts["profile.password"].exists)
        XCTAssertFalse(app.buttons["profile.signInDetails"].exists)
        press(.menu)
        waitForExistence(primaryAction)

        openProfile("Inside")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label,
                       "Certificate, and user name and password from the profile")
        XCTAssertFalse(app.staticTexts["profile.password"].exists)
        XCTAssertFalse(app.buttons["profile.signInDetails"].exists)
        screenshot("profile-credentials-in-profile")
        press(.menu)
        waitForExistence(primaryAction)

        // Everything saved: Sign-In Details opens with the focus on Connect.
        openProfile("Home")
        focus(cell("profile.signInDetails"))
        press(.select)
        waitForExistence(signInBar("Home"))
        XCTAssertEqual(text(of: userNameField), "jane")
        XCTAssertEqual(passwordField.placeholderValue, "Saved")
        XCTAssertEqual(savePasswordSwitch.value as? String, "1")
        waitForFocus(signInConnect)
        screenshot("sign-in-details")
        press(.menu)
        waitForExistence(app.navigationBars["Home"])
        press(.menu)
        waitForExistence(primaryAction)

        openProfile("Both")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate, user name and password")
        XCTAssertEqual(app.staticTexts["profile.password"].label, "Asked when you connect")
        XCTAssertTrue(app.buttons["profile.signInDetails"].exists)
        press(.select)
        waitForExistence(signInBar("Both"))
        XCTAssertTrue(userNameField.exists)
        XCTAssertTrue(passwordField.exists)
        XCTAssertTrue(keyPasswordField.exists)
        waitForFocus(userNameField)
        screenshot("sign-in-both-passwords")
        press(.menu)
        waitForExistence(app.navigationBars["Both"])
        press(.menu)
        waitForExistence(primaryAction)

        openProfile("Code")
        XCTAssertEqual(app.staticTexts["profile.code"].label, "Asked at each connect")
        press(.select)
        waitForExistence(signInBar("Code"))
        XCTAssertFalse(visibleCodeField.exists)
        XCTAssertEqual(passwordField.placeholderValue, "Saved")
        waitForFocus(hiddenCodeField)
        enter("123456", into: hiddenCodeField)
        screenshot("sign-in-hidden-code")
        connectFromSignIn()
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Code")

        focus(cell("main.settings"))
        press(.select)
        let note = app.staticTexts["settings.onDemandNote"]
        waitForExistence(note)
        XCTAssertEqual(note.label, "Not used with “Code”, which asks for sign-in details each time it connects.")
    }
}
