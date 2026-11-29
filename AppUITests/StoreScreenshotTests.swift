// The screenshots for the App Store: six screens with example data, in the dark appearance,
// attached as "store-1-…" to "store-6-…" in the order the store shows them. Run alone and
// export the attachments from the result bundle; the simulator "Apple TV 4K (4th
// generation)" gives pictures of 3840 × 2160.

import XCTest

final class StoreScreenshotTests: UITestCase {
    /// Profiles a user might have; the hosts are under the domains reserved for examples.
    /// Home carries the dates of a client certificate, so that its Profile screen shows the
    /// Certificate row.
    static let profiles = [
        "Home@home.example.net/certificate//recent",
        "Office@vpn.example.com",
        "Travel@travel.example.net",
    ]

    /// The address Add Profile shows: a plausible one in a home network, instead of the
    /// 127.0.0.1 the test mode listens on.
    static let shownAddress = "http://192.168.1.20:8080"

    /// How long the connection runs before the picture of the connected screen, so that
    /// duration and traffic show more than their first values.
    static let connectedTime: TimeInterval = 35

    func testStoreScreenshots() {
        launch(profiles: Self.profiles,
               arguments: ["--test-appearance", "dark", "--test-import-shown-address", Self.shownAddress])

        // Main, not connected, with the focus on Connect.
        waitForStatus("Not Connected")
        waitForLabel(primaryAction, "Connect")
        waitForFocus(cell("main.primaryAction"))
        storeScreenshot("store-3-main-not-connected")

        // The Profile screen of Home, with its Certificate row.
        openProfile("Home")
        waitForExistence(app.staticTexts["profile.certificate"])
        storeScreenshot("store-4-profile")
        press(.menu)
        waitForExistence(primaryAction)

        // Main, connected for a while.
        focus(cell("main.primaryAction"))
        press(.select)
        waitForStatus("Connected")
        waitForLabel(primaryAction, "Disconnect")
        for identifier in ["detail.server", "detail.since", "detail.ipv4", "detail.ipv6", "detail.received", "detail.sent"] {
            waitForExistence(app.staticTexts[identifier])
        }
        Thread.sleep(forTimeInterval: Self.connectedTime)
        waitForFocus(cell("main.primaryAction"))
        storeScreenshot("store-1-main-connected")

        // The Log of this connection, at its newest line.
        focus(cell("main.log"))
        press(.select)
        waitForExistence(app.navigationBars["Log"])
        waitForExistence(app.staticTexts["log.header"])
        let lines = readingItems
        wait(lines.firstMatch, "exists == true")
        waitForFocus(lines.element(boundBy: lines.count - 1))
        storeScreenshot("store-5-log")
        press(.menu)
        waitForFocus(cell("main.log"))

        // Settings.
        focus(cell("main.settings"))
        press(.select)
        waitForExistence(app.navigationBars["Settings"])
        waitForFocus(cell("settings.onDemand"))
        storeScreenshot("store-6-settings")
        press(.menu)
        waitForFocus(cell("main.settings"))

        // Add Profile with the address, the QR code and the code.
        focus(cell("main.addProfile"))
        press(.select)
        waitForExistence(app.navigationBars["Add OpenVPN Profile"])
        waitForExistence(codeText)
        waitForExistence(app.images["addProfile.qrCode"])
        waitForLabel(addressText, Self.shownAddress)
        waitForFocus(cell("addProfile.cancel"))
        storeScreenshot("store-2-add-profile")
    }

    /// Keeps a screenshot under exactly `name`, without the appearance and text size that
    /// `screenshot(_:)` adds.
    private func storeScreenshot(_ name: String) {
        // Lets the focus animation settle.
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
