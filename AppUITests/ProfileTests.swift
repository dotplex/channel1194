// The Profile screen: its rows, the certificate's dates, its button (Connect, Cancel or
// Disconnect, by the state of the profile), Rename and Delete Profile.

import XCTest

final class ProfileTests: UITestCase {
    /// Opens the profile in row `index` (1 is the first) from Main.
    private func openProfile(_ name: String, row index: Int) {
        waitForFocus(cell("main.primaryAction"))
        press(.down, times: index)
        waitForFocus(cell("main.profile.\(name)"))
        press(.select)
        waitForExistence(app.navigationBars[name])
        waitForFocus(cell("profile.primaryAction"))
    }

    /// The rows of a profile, and Connect from there, which returns to Main, connects and
    /// moves the checkmark.
    func testProfileRowsAndConnect() {
        launch()
        openProfile("Office", row: 2)
        XCTAssertEqual(app.staticTexts["profile.server"].label, "office.example")
        XCTAssertEqual(app.staticTexts["profile.port"].label, "1194, UDP")
        XCTAssertEqual(app.staticTexts["profile.signIn"].label, "Certificate")
        XCTAssertFalse(app.staticTexts["profile.added"].label.isEmpty)
        XCTAssertTrue(app.buttons["profile.rename"].exists)
        XCTAssertTrue(app.buttons["profile.delete"].exists)
        screenshot("profile")

        press(.select)
        waitForExistence(primaryAction)
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Office")
        wait(app.buttons["main.profile.Office"], "selected == true")
        XCTAssertFalse(app.buttons["main.profile.Home"].isSelected)
    }

    /// The Profile screen of the connected profile shows Disconnect, with the focus on it.
    /// Selecting it disconnects and stays on the screen: the button reads Connect and keeps
    /// the focus, and Main then shows Not Connected.
    func testDisconnectFromProfile() {
        launch()
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Home")

        openProfile("Home", row: 1)
        let button = app.buttons["profile.primaryAction"]
        waitForLabel(button, "Disconnect")
        screenshot("profile-connected")

        press(.select)
        waitForLabel(button, "Connect")
        XCTAssertTrue(app.navigationBars["Home"].exists)
        waitForFocus(cell("profile.primaryAction"))

        press(.menu)
        waitForExistence(primaryAction)
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
    }

    /// While one profile is connected, the Profile screen of another shows Connect, which
    /// returns to Main and connects that other profile instead.
    func testConnectOtherProfileWhileConnected() {
        launch()
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Home")

        openProfile("Office", row: 2)
        XCTAssertEqual(app.buttons["profile.primaryAction"].label, "Connect")
        press(.select)
        waitForExistence(primaryAction)
        waitForLabel(app.staticTexts["status.profile"], "Office")
        waitForStatus("Connected")
        waitForLabel(primaryAction, "Disconnect")
    }

    /// While a profile is connecting, its Profile screen shows Cancel. Selecting it stops the
    /// attempt and stays on the screen, where the button reads Connect again.
    func testCancelFromProfile() {
        // Slow steps, so that the attempt is still under way on the Profile screen.
        launch(stepDelay: 4000)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connecting…")

        openProfile("Home", row: 1)
        let button = app.buttons["profile.primaryAction"]
        waitForLabel(button, "Cancel")
        press(.select)
        waitForLabel(button, "Connect")
        XCTAssertTrue(app.navigationBars["Home"].exists)
        waitForFocus(cell("profile.primaryAction"))

        press(.menu)
        waitForExistence(primaryAction)
        waitForStatus("Not Connected")
        XCTAssertFalse(app.staticTexts["status.failure"].exists)
    }

    /// The Certificate row for a valid, an expired and a not yet valid certificate, and no
    /// row when the dates are unknown. The test mode sets the dates (see App/TestMode.swift).
    func testCertificateRow() {
        launch(profiles: ["Valid@valid.example/certificate//valid", "Old@old.example/certificate//expired",
                          "Future@future.example/certificate//not-yet-valid", "Unknown@unknown.example"])
        let row = app.staticTexts["profile.certificate"]
        let cases: [(String, String?)] = [
            ("Valid", "Valid until \(day("2125-02-22T12:00:00Z"))"),
            ("Old", "Expired on \(day("2025-02-22T12:00:00Z"))"),
            ("Future", "Valid from \(day("2125-03-03T12:00:00Z"))"),
            ("Unknown", nil),
        ]
        for (name, value) in cases {
            openProfile(name)
            XCTAssertTrue(app.staticTexts["profile.added"].exists)
            if let value {
                XCTAssertEqual(row.label, value, name)
            } else {
                XCTAssertFalse(row.exists, name)
            }
            if name == "Old" { screenshot("profile-certificate-expired") }
            press(.menu)
            waitForExistence(primaryAction)
        }
    }

    /// The day of an ISO 8601 date as the app writes a profile's dates.
    private func day(_ iso: String) -> String {
        ISO8601DateFormatter().date(from: iso)!.formatted(.dateTime.day().month(.wide).year())
    }

    /// Delete Profile asks first: Cancel keeps the profile, Delete removes it.
    func testDeleteWithConfirmation() {
        launch()
        openProfile("Office", row: 2)
        press(.down, until: cell("profile.delete"))

        press(.select)
        let alert = app.alerts["Delete “Office”?"]
        waitForExistence(alert)
        XCTAssertTrue(alert.staticTexts["The profile is removed from this Apple TV."].exists)
        screenshot("profile-delete-confirmation")
        // The alert's buttons sit side by side; Cancel has focus when it opens.
        press(.left, until: alert.buttons["Cancel"].firstMatch)
        press(.select)
        wait(alert, "exists == false")
        XCTAssertTrue(app.navigationBars["Office"].exists)

        press(.down, until: cell("profile.delete"))
        press(.select)
        waitForExistence(alert)
        press(.right, until: alert.buttons["Delete"].firstMatch)
        press(.select)
        waitForExistence(primaryAction)
        wait(app.buttons["main.profile.Office"], "exists == false")
        XCTAssertTrue(app.buttons["main.profile.Home"].exists)
        XCTAssertTrue(app.buttons["main.profile.Broken"].exists)
    }

    /// A deletion that fails is reported in an alert, and the profile stays.
    func testDeleteFailureShowsAlert() {
        launch(arguments: ["--test-fail-remove"])
        openProfile("Office", row: 2)
        press(.down, until: cell("profile.delete"))
        press(.select)
        let confirmation = app.alerts["Delete “Office”?"]
        waitForExistence(confirmation)
        press(.right, until: confirmation.buttons["Delete"].firstMatch)
        press(.select)

        let alert = app.alerts["The profile could not be deleted."]
        waitForExistence(alert)
        screenshot("profile-delete-failed")
        press(.select)
        wait(alert, "exists == false")
        XCTAssertTrue(app.buttons["main.profile.Office"].exists)
    }

    /// Rename opens a screen with the name in a text field; selecting it opens the system
    /// keyboard. The keys are typed with typeText, which a person would pick with the remote.
    func testRename() {
        launch()
        openProfile("Home", row: 1)
        press(.down, until: cell("profile.rename"))
        press(.select)
        waitForExistence(app.navigationBars["Rename"])
        let field = app.textFields["rename.field"]
        waitForExistence(field)
        XCTAssertEqual(field.value as? String, "Home")
        waitForFocus(field)
        screenshot("rename")

        press(.select)
        waitForExistence(app.keyboards.firstMatch)
        screenshot("rename-keyboard")
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Den\n")
        waitForExistence(app.navigationBars["Den"])
        // Focus comes back to Rename or, when the list is rebuilt with the new name, to
        // Connect; either way the screen has focus for Back.
        waitForExistence(app.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch)
        press(.menu)
        waitForExistence(app.buttons["main.profile.Den"])
        XCTAssertFalse(app.buttons["main.profile.Home"].exists)
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Den")
    }
}
