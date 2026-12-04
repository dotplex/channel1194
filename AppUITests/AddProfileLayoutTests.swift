// Add Profile at the largest text size: the steps, the address and Cancel must all fit on
// the screen, read from the frames of the elements rather than from their existence.

import UIKit
import XCTest

final class AddProfileLayoutTests: UITestCase {
    /// The longest IPv4 address the screen can show: a private IPv4 address of fifteen
    /// characters and a port of five digits, as the system picks when no preferred port is
    /// free.
    static let longestAddress = "http://192.168.200.208:58080"

    /// Longer than any IPv6 address the screen can show: eight groups of four digits, which
    /// the canonical form never writes with leading zeros, and a port of five digits.
    static let longestIPv6Address = "http://[2001:0db8:85a3:08d3:1319:8a2e:0370:7348]:65535"
    /// Where the screen breaks it: after the fourth group.
    static let longestIPv6Lines = ["http://[2001:0db8:85a3:08d3:", "1319:8a2e:0370:7348]:65535"]

    /// The address's minimum scale factor on the screen.
    static let minimumScaleFactor: CGFloat = 0.6

    func testLargestTextSize() throws {
        try checkLayout(address: Self.longestAddress, lines: [Self.longestAddress], textSize: "AccessibilityXXXL",
                        screenshotName: "add-profile-largest-text")
    }

    func testLargestTextSizeWithIPv6Address() throws {
        try checkLayout(address: Self.longestIPv6Address, lines: Self.longestIPv6Lines, textSize: "AccessibilityXXXL",
                        screenshotName: "add-profile-largest-text-ipv6")
    }

    func testDefaultTextSizeWithIPv6Address() throws {
        try checkLayout(address: Self.longestIPv6Address, lines: Self.longestIPv6Lines, textSize: "L",
                        screenshotName: "add-profile-ipv6")
    }

    /// Opens Add Profile showing `address` at `textSize` and checks that everything fits.
    /// `lines` are the lines the address is expected to stand on.
    private func checkLayout(address: String, lines: [String], textSize: String, screenshotName: String) throws {
        launch(profiles: [], textSize: textSize, arguments: ["--test-import-shown-address", address])
        waitForFocus(cell("main.addProfile"))
        press(.select)
        waitForExistence(app.navigationBars["Add OpenVPN Profile"])
        waitForExistence(codeText)
        let cancel = cell("addProfile.cancel")
        // Checked below, after the frames, which say more about a layout that does not fit.
        let cancelFocused = cancel.waitForFocus(timeout: 10)
        screenshot(screenshotName)

        let screen = app.windows.firstMatch.frame
        let title = app.navigationBars["Add OpenVPN Profile"].staticTexts["Add OpenVPN Profile"].frame
        let firstStep = app.staticTexts["Connect your iPhone or computer to the same network as this Apple TV."]
        let lastStep = app.staticTexts["Choose your .ovpn file."]
        XCTAssertEqual(addressText.label, address)
        for (name, element) in [("address", addressText), ("code", codeText), ("first step", firstStep),
                                ("last step", lastStep), ("Cancel", cancel)] {
            XCTAssertTrue(element.exists, "\(name) does not exist")
            XCTAssertTrue(screen.contains(element.frame), "\(name) at \(element.frame) is not inside \(screen)")
        }
        XCTAssertGreaterThanOrEqual(firstStep.frame.minY, title.maxY, "The first step runs under the title")
        XCTAssertGreaterThanOrEqual(cancel.frame.minY, lastStep.frame.maxY, "Cancel overlaps the last step")
        XCTAssertGreaterThanOrEqual(cancel.frame.minY, addressText.frame.maxY, "Cancel overlaps the address")

        // A shrunk text that still does not fit ends in "…" and is only as wide as the space
        // it got. It fits if it got at least the width of its longest line at the smallest
        // scale, and the height of all its lines; both are measured here in the font the
        // screen draws it in.
        let font = Self.font(textStyle: .title3, weight: .semibold, textSize: textSize)
        let needed = lines.map { Self.width(of: $0, font: font) }.max() ?? 0
        XCTAssertGreaterThanOrEqual(addressText.frame.width, (needed * Self.minimumScaleFactor).rounded(.down),
                                    "The address is cut off: \(addressText.frame.width) points for \(needed) at full size")
        let neededHeight = CGFloat(lines.count) * font.lineHeight * Self.minimumScaleFactor
        XCTAssertGreaterThanOrEqual(addressText.frame.height, neededHeight.rounded(.down),
                                    "The address lost a line: \(addressText.frame.height) points for \(lines.count)")
        if lines.count > 1 {
            // On one line it would be shorter than two lines at the smallest scale.
            XCTAssertGreaterThan(addressText.frame.height, font.lineHeight * 1.1,
                                 "The address stands on one line: \(addressText.frame.height) points")
        }

        XCTAssertTrue(cancelFocused, "Cancel never took the focus")

        // The QR code keeps its size: 520 points or the nearest whole number of points per
        // module below it.
        let qrCode = app.images["addProfile.qrCode"].frame
        XCTAssertGreaterThanOrEqual(qrCode.width, 450)
        XCTAssertTrue(screen.contains(qrCode))

        press(.menu)
        waitForStatus("No Profile Yet")
    }

    /// The system font of `textStyle` at the UIKit content size category `textSize` (without
    /// its prefix), with Bold Text as the system has it.
    static func font(textStyle: UIFont.TextStyle, weight: UIFont.Weight, textSize: String) -> UIFont {
        let category = UIContentSizeCategory(rawValue: "UICTContentSizeCategory\(textSize)")
        var traits = [UITraitCollection(preferredContentSizeCategory: category)]
        if UIAccessibility.isBoldTextEnabled { traits.append(UITraitCollection(legibilityWeight: .bold)) }
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: textStyle,
                                                            compatibleWith: UITraitCollection(traitsFrom: traits))
        let descriptor = base.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: 0)
    }

    /// The width of `text` in `font`.
    static func width(of text: String, font: UIFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
