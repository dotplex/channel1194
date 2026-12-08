// The main screen: first launch, a failed first load, connecting, reconnecting,
// cancelling, failing (also for a certificate's dates and a server that does not answer),
// and leaving the app.

import XCTest

final class MainScreenTests: UITestCase {
    /// Without profiles: the empty form, its texts, focus on Add OpenVPN Profile, which opens
    /// the Add OpenVPN Profile page.
    func testFirstLaunch() {
        launch(profiles: [])
        waitForStatus("No Profile Yet")
        XCTAssertTrue(app.staticTexts["Add an OpenVPN profile (an .ovpn file) from your VPN provider or your own server to connect this Apple TV."].exists)
        let declaration = app.staticTexts["status.declaration"]
        XCTAssertTrue(declaration.exists)
        // The app's name comes from the bundle; the application element carries it too.
        XCTAssertFalse(app.label.isEmpty)
        XCTAssertTrue(declaration.label.hasPrefix("\(app.label) collects no data."), declaration.label)
        XCTAssertTrue(app.buttons["main.settings"].exists)
        XCTAssertFalse(primaryAction.exists)
        waitForFocus(cell("main.addProfile"))
        screenshot("main-first-launch")

        press(.select)
        waitForExistence(app.navigationBars["Add OpenVPN Profile"])
        press(.menu)
        waitForFocus(cell("main.addProfile"))
    }

    /// The VPN settings cannot be read at launch: one sentence and Try Again instead of the
    /// profiles; Try Again loads them.
    func testFailedFirstLoad() {
        launch(arguments: ["--test-fail-load"])
        let failure = app.staticTexts["status.loadFailure"]
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The VPN settings of this Apple TV could not be read.")
        XCTAssertFalse(statusTitle.exists)
        XCTAssertFalse(primaryAction.exists)
        XCTAssertFalse(app.buttons["main.addProfile"].exists)
        XCTAssertFalse(app.buttons["main.profile.Home"].exists)
        XCTAssertTrue(app.buttons["main.settings"].exists)
        waitForFocus(cell("main.tryAgain"))
        screenshot("main-load-failed")

        press(.select)
        waitForStatus("Not Connected")
        XCTAssertFalse(failure.exists)
        XCTAssertFalse(app.buttons["main.tryAgain"].exists)
        waitForExistence(app.buttons["main.profile.Home"])
        waitForExistence(app.buttons["main.profile.Broken"])
        press(.up, until: cell("main.primaryAction"), limit: 8)
        waitForLabel(primaryAction, "Connect")
    }

    /// Without profiles, the first-launch form appears only after a load that succeeded.
    func testFailedFirstLoadWithoutProfiles() {
        launch(profiles: [], arguments: ["--test-fail-load"])
        waitForExistence(app.staticTexts["status.loadFailure"])
        XCTAssertFalse(statusTitle.exists)
        XCTAssertFalse(app.staticTexts["status.declaration"].exists)
        XCTAssertFalse(app.buttons["main.addProfile"].exists)
        waitForFocus(cell("main.tryAgain"))

        press(.select)
        waitForStatus("No Profile Yet")
        XCTAssertFalse(app.staticTexts["status.loadFailure"].exists)
        XCTAssertTrue(app.staticTexts["status.declaration"].exists)
        press(.up, until: cell("main.addProfile"), limit: 4)
    }

    /// With profiles, focus is on Connect at launch and the profile used last has the checkmark.
    func testFocusOnConnectAtLaunch() {
        launch()
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
        waitForFocus(cell("main.primaryAction"))
        XCTAssertTrue(app.buttons["main.profile.Home"].isSelected)
        XCTAssertFalse(app.buttons["main.profile.Office"].isSelected)
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Home")
        XCTAssertEqual(app.staticTexts["detail.server"].label, "home.example")
        XCTAssertFalse(app.staticTexts["detail.since"].exists)
        screenshot("main-not-connected")
    }

    /// Connect → Connecting… with its step → Connected with the rows → Disconnect →
    /// Disconnecting… → Not Connected, with focus on the one button throughout.
    func testConnectAndDisconnect() {
        launch(stepDelay: 700, stopDelay: 1500)
        waitForFocus(cell("main.primaryAction"))

        press(.select)
        waitForStatus("Connecting…")
        waitForLabel(primaryAction, "Cancel")
        XCTAssertTrue(app.staticTexts["status.step"].exists)
        screenshot("main-connecting")

        waitForStatus("Connected")
        waitForLabel(primaryAction, "Disconnect")
        for identifier in ["detail.server", "detail.since", "detail.ipv4", "detail.ipv6", "detail.received", "detail.sent"] {
            waitForExistence(app.staticTexts[identifier])
        }
        XCTAssertEqual(app.staticTexts["detail.server"].label, "home.example")
        XCTAssertFalse(app.staticTexts["status.step"].exists)
        wait(app.buttons["main.profile.Home"], "label CONTAINS 'Connected'")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        screenshot("main-connected")

        press(.select)
        waitForStatus("Disconnecting…")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        screenshot("main-disconnecting")

        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
        XCTAssertFalse(app.staticTexts["detail.since"].exists)
        XCTAssertFalse(app.staticTexts["status.failure"].exists)
        waitForFocus(cell("main.primaryAction"))
    }

    /// Connected → Reconnecting…, with Disconnect and focus kept and the Since row still
    /// counting from the first connect → Connected again, with Since counting anew.
    func testReconnecting() {
        launch(stepDelay: 200, arguments: ["--test-reconnect-after", "5000", "--test-reconnect-for", "4000"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        let since = app.staticTexts["detail.since"]
        waitForExistence(since)
        wait(since, seconds { $0 >= 3 })

        waitForStatus("Reconnecting…", timeout: 10)
        waitForLabel(primaryAction, "Disconnect")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        XCTAssertTrue(since.exists)
        XCTAssertGreaterThanOrEqual(Self.seconds(since.label) ?? 0, 4, since.label)
        XCTAssertFalse(app.staticTexts["status.failure"].exists)
        XCTAssertFalse(app.staticTexts["status.step"].exists)
        screenshot("main-reconnecting")

        waitForStatus("Connected", timeout: 10)
        wait(since, seconds { $0 < 3 })
        waitForLabel(primaryAction, "Disconnect")
        XCTAssertTrue(cell("main.primaryAction").hasFocus)
        wait(app.buttons["main.profile.Home"], "label CONTAINS 'Connected'")
    }

    /// The seconds in a duration under a minute, such as "7 secs".
    private static func seconds(_ label: String) -> Int? {
        Int(label.prefix { $0.isNumber })
    }

    /// Holds when the element's label is a duration in seconds that satisfies `condition`.
    private func seconds(_ condition: @escaping @Sendable (Int) -> Bool) -> NSPredicate {
        NSPredicate { object, _ in
            MainActor.assumeIsolated {
                (object as? XCUIElement).flatMap { Self.seconds($0.label) }.map(condition) ?? false
            }
        }
    }

    /// Cancel while connecting ends the attempt without a failure.
    func testCancelWhileConnecting() {
        launch(stepDelay: 3000)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connecting…")
        waitForLabel(primaryAction, "Cancel")
        press(.select)
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
        XCTAssertFalse(app.staticTexts["status.failure"].exists)
        waitForFocus(cell("main.primaryAction"))
    }

    /// A server whose name cannot be resolved: the reason stays in the status area and focus
    /// stays on Connect. The next attempt clears it.
    func testFailureShowsReason() {
        launch(profiles: ["Broken@unreachable.invalid", "Home@home.example"], stepDelay: 1500)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        let failure = app.staticTexts["status.failure"]
        waitForExistence(failure)
        XCTAssertEqual(failure.label, "The server's name could not be found.")
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
        waitForFocus(cell("main.primaryAction"))
        screenshot("main-failed")

        press(.select)
        wait(failure, "exists == false")
    }

    /// A profile whose certificate has expired fails at Connect with the date, without
    /// asking for the password it needs; focus stays on Connect.
    func testExpiredCertificate() {
        launch(profiles: ["Old@old.example/password//expired", "Home@home.example"])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        let failure = app.staticTexts["status.failure"]
        waitForExistence(failure)
        let expiry = ISO8601DateFormatter().date(from: "2025-02-22T12:00:00Z")!
        XCTAssertEqual(failure.label,
                       "The profile's certificate expired on \(expiry.formatted(.dateTime.day().month(.wide).year())). Add a new profile.")
        XCTAssertFalse(app.navigationBars["Sign In to “Old”"].exists)
        waitForStatus("Not Connected")
        XCTAssertEqual(app.staticTexts["status.profile"].label, "Old")
        waitForFocus(cell("main.primaryAction"))
        assertFitsOnScreen(failure)
        screenshot("main-certificate-expired")
    }

    /// A server that does not answer: for a profile with a client certificate the sentence
    /// names the certificate as a possible cause, for one without it does not.
    func testSilentServer() {
        launch(profiles: ["Quiet@quiet.silent", "Plain@plain.silent/password-only/saved"], stepDelay: 300)
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        let failure = app.staticTexts["status.failure"]
        waitForExistence(failure)
        XCTAssertEqual(failure.label,
                       "The server did not answer. It may be unreachable, or it may not accept the profile's certificate.")
        waitForFocus(cell("main.primaryAction"))
        assertFitsOnScreen(failure)
        screenshot("main-silent-server")

        press(.down, until: cell("main.profile.Plain"))
        press(.select)
        waitForExistence(app.navigationBars["Plain"])
        waitForFocus(cell("profile.primaryAction"))
        press(.select)
        waitForExistence(primaryAction)
        waitForLabel(failure, "The server did not answer.", timeout: 15)
    }

    /// `element` is drawn whole: its text wraps inside the screen rather than running off it.
    private func assertFitsOnScreen(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(element.frame), "\(element.frame) is not inside \(screen)", file: file, line: line)
        XCTAssertGreaterThan(element.frame.height, 0, file: file, line: line)
    }

    /// Back on the main screen leaves the app for the Home Screen.
    func testBackOnMainLeavesApp() {
        launch()
        waitForFocus(cell("main.primaryAction"))
        press(.menu)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
    }
}
