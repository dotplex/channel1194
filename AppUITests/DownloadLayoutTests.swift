// The Add OpenVPN Profile page and Download Profile at the largest text size: every text,
// row and field must stand whole on the screen, read from the frames of the elements
// rather than from their existence, as for Send from iPhone or Computer.

import UIKit
import XCTest

final class DownloadLayoutTests: UITestCase {
    private static let textSize = "AccessibilityXXXL"

    func testOptionsPageAtLargestTextSize() {
        launch(profiles: [], textSize: Self.textSize)
        openAddOptions()
        screenshot("add-options-largest-text")

        let title = addOptionsBar.staticTexts[Self.addOptionsTitle]
        let hint = app.staticTexts["addOptions.hint"]
        let send = cell("addOptions.send")
        let sendExplanation = app.staticTexts["addOptions.sendExplanation"]
        let downloadRow = cell("addOptions.download")
        let downloadExplanation = app.staticTexts["addOptions.downloadExplanation"]
        checkInsideScreen([("title", title), ("hint", hint), ("Send row", send), ("its explanation", sendExplanation),
                           ("Download row", downloadRow), ("its explanation", downloadExplanation)])
        XCTAssertGreaterThanOrEqual(send.frame.minY, title.frame.maxY, "The first row runs under the title")
        XCTAssertGreaterThanOrEqual(sendExplanation.frame.minY, send.frame.maxY, "The first explanation overlaps its row")
        XCTAssertGreaterThanOrEqual(downloadRow.frame.minY, sendExplanation.frame.maxY,
                                    "The second row overlaps the first explanation")
        XCTAssertGreaterThanOrEqual(downloadExplanation.frame.minY, downloadRow.frame.maxY,
                                    "The second explanation overlaps its row")
        checkWhole(hint, textStyle: .body)
        checkWhole(sendExplanation, textStyle: .footnote)
        checkWhole(downloadExplanation, textStyle: .footnote)
        XCTAssertTrue(send.hasFocus, "The first row does not have the focus")
    }

    func testDownloadProfileAtLargestTextSize() {
        launch(profiles: [], textSize: Self.textSize)
        openDownloadProfile()
        screenshot("download-largest-text")

        let title = downloadBar.staticTexts[Self.downloadTitle]
        let hint = app.staticTexts["download.hint"]
        let label = app.staticTexts["Web Address"]
        let downloadRow = downloadButton
        let cancel = cell("download.cancel")
        checkInsideScreen([("title", title), ("hint", hint), ("label", label), ("field", downloadField),
                           ("Download", downloadRow), ("Cancel", cancel)])
        XCTAssertGreaterThanOrEqual(label.frame.minY, title.frame.maxY, "The label runs under the title")
        XCTAssertGreaterThanOrEqual(hint.frame.minY, title.frame.maxY, "The hint runs under the title")
        XCTAssertGreaterThanOrEqual(downloadField.frame.minY, label.frame.maxY, "The field overlaps its label")
        XCTAssertGreaterThanOrEqual(downloadRow.frame.minY, downloadField.frame.maxY, "Download overlaps the field")
        XCTAssertGreaterThanOrEqual(cancel.frame.minY, downloadRow.frame.maxY, "Cancel overlaps Download")
        checkWhole(hint, textStyle: .body)
        XCTAssertTrue(downloadField.hasFocus, "The field does not have the focus")

        // The longest failure sentence in place of the hint.
        download("example.com/silent.ovpn")
        let failure = downloadFailure
        waitForExistence(failure)
        screenshot("download-largest-text-failed")
        checkInsideScreen([("failure", failure), ("field", downloadField), ("Download", downloadRow), ("Cancel", cancel)])
        XCTAssertGreaterThanOrEqual(failure.frame.minY, title.frame.maxY, "The failure runs under the title")
        checkWhole(failure, textStyle: .body)
    }

    private func checkInsideScreen(_ elements: [(String, XCUIElement)], file: StaticString = #filePath, line: UInt = #line) {
        let screen = app.windows.firstMatch.frame
        for (name, element) in elements {
            XCTAssertTrue(element.exists, "\(name) does not exist", file: file, line: line)
            XCTAssertTrue(screen.contains(element.frame), "\(name) at \(element.frame) is not inside \(screen)",
                          file: file, line: line)
        }
    }

    /// Checks that the text of `element` got the height its lines need at its width in the
    /// system font of `textStyle`: a text cut off ends in "…" and is only as high as the
    /// lines it kept, a whole line less than it needs.
    private func checkWhole(_ element: XCUIElement, textStyle: UIFont.TextStyle,
                            file: StaticString = #filePath, line: UInt = #line) {
        let font = AddProfileLayoutTests.font(textStyle: textStyle, weight: .regular, textSize: Self.textSize)
        let frame = element.frame
        let needed = (element.label as NSString).boundingRect(
            with: CGSize(width: frame.width + 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height
        // Half a line of tolerance for the leading the list's own text uses.
        XCTAssertGreaterThanOrEqual(frame.height, (needed - font.lineHeight / 2).rounded(.down),
                                    "“\(element.label)” is cut off: \(frame.height) points for \(needed)",
                                    file: file, line: line)
    }
}
