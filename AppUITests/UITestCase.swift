// Shared steps for the interface tests. They drive the app only with the remote and read
// what is on screen, and what has focus, from the accessibility tree.

import XCTest

@MainActor
class UITestCase: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared
    /// The text size of the last launch, if one was set; it goes into screenshot names.
    private(set) var textSize: String?

    /// Three profiles: two that connect and one whose server name cannot be resolved.
    static let standardProfiles = ["Home@home.example", "Office@office.example", "Broken@unreachable.invalid"]

    /// Launches the app in its test mode with `profiles` ("Name@host") and any further
    /// test-mode `arguments`. `textSize` is a UIKit content size category without its
    /// prefix, such as "L" (the default) or "AccessibilityXXXL"; nil keeps the simulator's
    /// setting, or the one of TEST_TEXT_SIZE.
    func launch(profiles: [String] = standardProfiles, stepDelay: Int? = nil, stopDelay: Int? = nil,
                textSize: String? = nil, arguments extra: [String] = []) {
        var arguments = ["--test-mode"] + extra
        for profile in profiles { arguments += ["--test-profile", profile] }
        if let stepDelay { arguments += ["--test-step-delay", String(stepDelay)] }
        if let stopDelay { arguments += ["--test-stop-delay", String(stopDelay)] }
        // Set TEST_RUNNER_TEST_APPEARANCE=light or dark for xcodebuild to take screenshots
        // in that appearance.
        if let appearance = ProcessInfo.processInfo.environment["TEST_APPEARANCE"] {
            arguments += ["--test-appearance", appearance]
        }
        // Set TEST_RUNNER_TEST_TEXT_SIZE=AccessibilityXXXL (or any other size) for xcodebuild
        // to run the tests at that text size. The argument domain of the defaults overrides
        // the simulator's setting for this launch only.
        self.textSize = textSize ?? ProcessInfo.processInfo.environment["TEST_TEXT_SIZE"]
        if let size = self.textSize {
            arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
        }
        continueAfterFailure = false
        app.launchArguments = arguments
        app.launch()
    }

    // MARK: - Elements

    var primaryAction: XCUIElement { app.buttons["main.primaryAction"] }
    var statusTitle: XCUIElement { app.staticTexts["status.title"] }
    var readingItems: XCUIElementQuery { app.staticTexts.matching(identifier: "reading.item") }

    /// The list cell that holds the element with `identifier`; cells take the focus.
    func cell(_ identifier: String) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "identifier == %@", identifier)).firstMatch
    }

    // MARK: - Waiting

    /// Waits until `predicate` holds for `element`.
    func wait(_ element: XCUIElement, _ predicate: NSPredicate, timeout: TimeInterval = 10,
              file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(element) never matched \(predicate)", file: file, line: line)
    }

    func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 10,
              file: StaticString = #filePath, line: UInt = #line) {
        wait(element, NSPredicate(format: format), timeout: timeout, file: file, line: line)
    }

    func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 10,
                      file: StaticString = #filePath, line: UInt = #line) {
        wait(element, NSPredicate(format: "label == %@", label), timeout: timeout, file: file, line: line)
    }

    func waitForExistence(_ element: XCUIElement, timeout: TimeInterval = 10,
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element) does not exist", file: file, line: line)
    }

    func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 10,
                      file: StaticString = #filePath, line: UInt = #line) {
        wait(element, "hasFocus == true", timeout: timeout, file: file, line: line)
    }

    func waitForStatus(_ title: String, timeout: TimeInterval = 10,
                       file: StaticString = #filePath, line: UInt = #line) {
        waitForLabel(statusTitle, title, timeout: timeout, file: file, line: line)
    }

    // MARK: - Remote

    func press(_ button: XCUIRemote.Button, times: Int = 1) {
        for _ in 0..<times { remote.press(button) }
    }

    /// Presses `button` until `element` has focus, at most `limit` times.
    func press(_ button: XCUIRemote.Button, until element: XCUIElement, limit: Int = 6,
               file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0...limit {
            if element.waitForFocus(timeout: 1.5) { return }
            remote.press(button)
        }
        XCTFail("\(element) never took focus", file: file, line: line)
    }

    /// Presses `button` in quick runs until `element` has focus, at most `limit` times:
    /// for long lists, where waiting after every press would take minutes. Pressing on at
    /// the end of a list does nothing.
    func pressQuickly(_ button: XCUIRemote.Button, until element: XCUIElement, limit: Int,
                      file: StaticString = #filePath, line: UInt = #line) {
        var pressed = 0
        while pressed < limit, !element.hasFocus {
            let run = min(15, limit - pressed)
            press(button, times: run)
            pressed += run
        }
        XCTAssertTrue(element.waitForFocus(timeout: 3), "\(element) never took focus", file: file, line: line)
    }

    // MARK: - Screenshots

    /// Keeps a screenshot of the screen in the test results under `name`.
    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        let appearance = ProcessInfo.processInfo.environment["TEST_APPEARANCE"] ?? "system"
        attachment.name = "\(name)-\(appearance)" + (textSize.map { "-\($0)" } ?? "")
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
extension XCUIElement {
    /// Whether the element has focus within `timeout`.
    func waitForFocus(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
