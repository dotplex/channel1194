// The Log screen, Settings, Privacy Policy and Licenses.

import XCTest

final class LogAndSettingsTests: UITestCase {
    /// Before any session the log is empty; after one it opens at the newest line, scrolls
    /// with the remote and Back leaves it.
    func testLog() {
        launch()
        waitForFocus(cell("main.primaryAction"))
        press(.down, until: cell("main.log"), limit: 8)
        press(.select)
        waitForExistence(app.navigationBars["Log"])
        waitForExistence(app.staticTexts["No Log"])
        screenshot("log-empty")
        press(.menu)
        waitForFocus(cell("main.log"))

        press(.up, until: cell("main.primaryAction"), limit: 8)
        press(.select)
        waitForStatus("Connected")
        press(.select)
        waitForStatus("Not Connected")

        press(.down, until: cell("main.log"), limit: 8)
        press(.select)
        waitForExistence(app.navigationBars["Log"])
        let header = app.staticTexts["log.header"]
        waitForExistence(header)
        XCTAssertTrue(header.label.hasPrefix("Home, "), header.label)
        let lines = readingItems
        wait(lines.firstMatch, "exists == true")
        XCTAssertGreaterThan(lines.count, 4)
        let last = lines.element(boundBy: lines.count - 1)
        XCTAssertTrue(last.label.hasSuffix("Disconnected"), last.label)
        waitForFocus(last)
        screenshot("log")

        press(.up, until: lines.element(boundBy: 0), limit: lines.count + 2)
        XCTAssertTrue(lines.element(boundBy: 0).label.contains("Connecting to home.example"))
        press(.menu)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.log"))
    }

    /// A log of many screens, read in more than one page: it opens at the newest line, the
    /// remote scrolls up to the first line and down again under the header, and Back leaves.
    func testLongLog() {
        let count = 210
        launch(arguments: ["--test-log-lines", String(count)])
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        press(.down, until: cell("main.log"), limit: 8)
        press(.select)
        waitForExistence(app.navigationBars["Log"])
        let header = app.staticTexts["log.header"]
        waitForExistence(header)
        XCTAssertTrue(header.label.hasPrefix("Home, "), header.label)

        // The seven lines up to Connected, then the extra ones.
        let lines = readingItems
        wait(lines.element(boundBy: 7 + count - 1), "exists == true")
        XCTAssertEqual(lines.count, 7 + count)
        let first = lines.element(boundBy: 0)
        let last = lines.element(boundBy: 7 + count - 1)
        XCTAssertTrue(last.label.hasSuffix("Test line \(count) of \(count)"), last.label)
        waitForFocus(last)
        XCTAssertTrue(last.isHittable)
        XCTAssertFalse(first.isHittable)
        let headerFrame = header.frame
        screenshot("log-long-newest")

        pressQuickly(.up, until: first, limit: 7 + count + 20)
        XCTAssertTrue(first.label.contains("Connecting to home.example"), first.label)
        XCTAssertTrue(first.isHittable)
        XCTAssertFalse(last.isHittable)
        XCTAssertEqual(header.frame, headerFrame)
        screenshot("log-long-first")

        pressQuickly(.down, until: last, limit: 7 + count + 20)
        XCTAssertTrue(last.isHittable)
        XCTAssertEqual(header.frame, headerFrame)
        press(.menu)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.log"))
    }

    /// Settings: Connect On Demand, Privacy Policy, Licenses, a licence text that scrolls,
    /// and Back all the way to Main.
    func testSettings() {
        launch()
        waitForFocus(cell("main.primaryAction"))
        press(.down, until: cell("main.settings"), limit: 8)
        press(.select)
        waitForExistence(app.navigationBars["Settings"])
        let onDemand = app.switches["settings.onDemand"]
        waitForExistence(onDemand)
        waitForFocus(cell("settings.onDemand"))
        XCTAssertEqual(onDemand.value as? String, "0")
        XCTAssertEqual(app.staticTexts["settings.name"].label, app.label)
        XCTAssertTrue(app.staticTexts["settings.version"].label.hasPrefix("Version "))
        XCTAssertTrue(app.staticTexts["Not affiliated with OpenVPN Inc."].exists)
        screenshot("settings")

        press(.select)
        wait(onDemand, "value == '1'")
        press(.select)
        wait(onDemand, "value == '0'")

        press(.down, until: cell("settings.privacy"))
        screenshot("settings-privacy-focused")
        press(.select)
        waitForExistence(app.navigationBars["Privacy Policy"])
        wait(readingItems.firstMatch, "exists == true")
        XCTAssertTrue(readingItems.matching(NSPredicate(format: "label BEGINSWITH 'This app collects no data.'")).firstMatch.exists)
        waitForFocus(readingItems.element(boundBy: 0))
        screenshot("privacy-policy")
        press(.menu)
        waitForFocus(cell("settings.privacy"))

        press(.down, until: cell("settings.licenses"))
        press(.select)
        waitForExistence(app.navigationBars["Licenses"])
        let entries = ["openvpn3", "openssl", "asio", "lz4", "noble-curves", "noble-hashes", "noble-ciphers", "app"]
        for entry in entries { waitForExistence(app.buttons["license.\(entry)"]) }
        waitForFocus(cell("license.openvpn3"))
        screenshot("licenses")

        // The longest text: moving down scrolls it.
        press(.select)
        waitForExistence(app.navigationBars["OpenVPN 3 Core"])
        let first = readingItems.element(boundBy: 0)
        waitForFocus(first)
        XCTAssertTrue(readingItems.matching(NSPredicate(format: "label CONTAINS 'Mozilla Public License'")).firstMatch.exists)
        screenshot("license-text")
        let top = first.frame.minY
        press(.down, times: 20)
        let twentieth = readingItems.element(boundBy: 20)
        waitForFocus(twentieth)
        let scrolled = NSPredicate { object, _ in
            MainActor.assumeIsolated { (object as? XCUIElement).map { $0.frame.minY < top - 200 } ?? false }
        }
        wait(first, scrolled)
        screenshot("license-text-scrolled")
        press(.menu)
        waitForFocus(cell("license.openvpn3"))

        // A short text, scrolled to its end.
        press(.down, until: cell("license.lz4"))
        press(.select)
        waitForExistence(app.navigationBars["LZ4"])
        let lz4 = readingItems
        wait(lz4.firstMatch, "exists == true")
        press(.down, until: lz4.element(boundBy: lz4.count - 1), limit: lz4.count + 2)
        XCTAssertTrue(lz4.element(boundBy: lz4.count - 1).label.contains("SUCH DAMAGE"))

        press(.menu)
        waitForFocus(cell("license.lz4"))

        // The app's own licence, under the app's name.
        press(.down, until: cell("license.app"))
        press(.select)
        waitForExistence(app.navigationBars[app.label])
        wait(readingItems.firstMatch, "exists == true")
        XCTAssertTrue(readingItems.matching(NSPredicate(format: "label CONTAINS 'MIT License'")).firstMatch.exists)

        press(.menu)
        waitForExistence(app.navigationBars["Licenses"])
        press(.menu)
        waitForExistence(app.navigationBars["Settings"])
        press(.menu)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.settings"))
    }
}
