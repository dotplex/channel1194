// Add Profile at the largest text size: the steps, the address and Cancel must all fit on
// the screen, read from the frames of the elements rather than from their existence.

import UIKit
import XCTest

final class AddProfileLayoutTests: UITestCase {
    /// The longest address the screen can show: a private IPv4 address of fifteen characters
    /// and a port of five digits, as the system picks when no preferred port is free.
    static let longestAddress = "http://192.168.200.208:58080"

    /// The address's minimum scale factor on the screen.
    static let minimumScaleFactor: CGFloat = 0.6

    func testLargestTextSize() throws {
        let textSize = "AccessibilityXXXL"
        launch(profiles: [], textSize: textSize, arguments: ["--test-import-shown-address", Self.longestAddress])
        waitForFocus(cell("main.addProfile"))
        press(.select)
        waitForExistence(app.navigationBars["Add OpenVPN Profile"])
        waitForExistence(codeText)
        let cancel = cell("addProfile.cancel")
        // Checked below, after the frames, which say more about a layout that does not fit.
        let cancelFocused = cancel.waitForFocus(timeout: 10)
        screenshot("add-profile-largest-text")

        let screen = app.windows.firstMatch.frame
        let title = app.navigationBars["Add OpenVPN Profile"].staticTexts["Add OpenVPN Profile"].frame
        let firstStep = app.staticTexts["Connect your iPhone or computer to the same network as this Apple TV."]
        let lastStep = app.staticTexts["Choose your .ovpn file."]
        XCTAssertEqual(addressText.label, Self.longestAddress)
        for (name, element) in [("address", addressText), ("code", codeText), ("first step", firstStep),
                                ("last step", lastStep), ("Cancel", cancel)] {
            XCTAssertTrue(element.exists, "\(name) does not exist")
            XCTAssertTrue(screen.contains(element.frame), "\(name) at \(element.frame) is not inside \(screen)")
        }
        XCTAssertGreaterThanOrEqual(firstStep.frame.minY, title.maxY, "The first step runs under the title")
        XCTAssertGreaterThanOrEqual(cancel.frame.minY, lastStep.frame.maxY, "Cancel overlaps the last step")
        XCTAssertGreaterThanOrEqual(cancel.frame.minY, addressText.frame.maxY, "Cancel overlaps the address")

        // A shrunk text that still does not fit ends in "…" and is only as wide as the space
        // it got. It fits if it got at least its width at the smallest scale; the width is
        // measured here in the font the screen draws it in.
        let needed = Self.width(of: Self.longestAddress, textStyle: .title3, weight: .semibold, textSize: textSize)
        XCTAssertGreaterThanOrEqual(addressText.frame.width, (needed * Self.minimumScaleFactor).rounded(.down),
                                    "The address is cut off: \(addressText.frame.width) points for \(needed) at full size")

        XCTAssertTrue(cancelFocused, "Cancel never took the focus")

        // The QR code keeps its size: 520 points or the nearest whole number of points per
        // module below it.
        let qrCode = app.images["addProfile.qrCode"].frame
        XCTAssertGreaterThanOrEqual(qrCode.width, 450)
        XCTAssertTrue(screen.contains(qrCode))

        press(.menu)
        waitForStatus("No Profile Yet")
    }

    /// The width of `text` in the system font of `textStyle` at the UIKit content size
    /// category `textSize` (without its prefix), with Bold Text as the system has it.
    static func width(of text: String, textStyle: UIFont.TextStyle, weight: UIFont.Weight,
                      textSize: String) -> CGFloat {
        let category = UIContentSizeCategory(rawValue: "UICTContentSizeCategory\(textSize)")
        var traits = [UITraitCollection(preferredContentSizeCategory: category)]
        if UIAccessibility.isBoldTextEnabled { traits.append(UITraitCollection(legibilityWeight: .bold)) }
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: textStyle,
                                                            compatibleWith: UITraitCollection(traitsFrom: traits))
        let descriptor = base.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        let font = UIFont(descriptor: descriptor, size: 0)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
