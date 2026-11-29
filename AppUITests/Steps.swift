// Steps shared by the import and sign-in tests: reaching Add Profile and sending a profile
// as the page would, moving the focus to an element, typing into a field of the Sign In
// screen, and opening a profile from Main.

import XCTest

@MainActor
extension UITestCase {
    // MARK: - Add Profile

    var addressText: XCUIElement { app.staticTexts["addProfile.address"] }
    var codeText: XCUIElement { app.staticTexts["addProfile.code"] }

    /// The code on screen, without its space.
    var shownCode: String { codeText.label.replacingOccurrences(of: " ", with: "") }

    /// From Main to a waiting Add Profile screen; returns the sender for the address on
    /// screen. Without profiles the focus starts on Add Profile; with profiles it is moved
    /// down to "Add Profile…" first.
    @discardableResult
    func openAddProfile(file: StaticString = #filePath, line: UInt = #line) throws -> ImportSender {
        focus(cell("main.addProfile"), file: file, line: line)
        press(.select)
        waitForExistence(app.navigationBars["Add OpenVPN Profile"], file: file, line: line)
        waitForExistence(codeText, file: file, line: line)
        return try XCTUnwrap(ImportSender(address: addressText.label), addressText.label, file: file, line: line)
    }

    /// Sends `profile` with the code on screen and the key in the page.
    func sendWithShownCode(_ sender: ImportSender, _ profile: String = TestProfiles.good,
                           typedName: String = "") throws -> ImportSender.UploadResult {
        let key = try XCTUnwrap(sender.fetchPublicKey())
        return try sender.send(profile, typedName: typedName, code: shownCode, publicKey: key)
    }

    /// One profile sent from the page: what the page keeps for its second upload.
    struct SentProfile {
        var sender: ImportSender
        var publicKey: Data
        var code: String
        var result: ImportSender.UploadResult

        /// The second upload, with the key and the code of the first.
        func sendSignIn(userName: String? = nil, password: String? = nil,
                        keyPassword: String? = nil) throws -> ImportSender.UploadResult {
            try sender.sendSignIn(userName: userName, password: password, keyPassword: keyPassword, code: code,
                                  publicKey: publicKey)
        }
    }

    /// From Main: opens Add Profile and sends `profile` under `name`.
    func sendProfile(_ profile: String, name: String, file: StaticString = #filePath,
                     line: UInt = #line) throws -> SentProfile {
        let sender = try openAddProfile(file: file, line: line)
        let key = try XCTUnwrap(sender.fetchPublicKey(), file: file, line: line)
        let code = shownCode
        let result = try sender.send(profile, typedName: name, code: code, publicKey: key)
        return SentProfile(sender: sender, publicKey: key, code: code, result: result)
    }

    // MARK: - Focus

    /// The row or field that has focus now. Containers can report focus too, so only the
    /// kinds of element that take it are asked.
    var focusedElement: XCUIElement {
        let focused = NSPredicate(format: "hasFocus == true")
        for query in [app.cells, app.textFields, app.secureTextFields, app.buttons, app.switches] {
            let element = query.matching(focused).firstMatch
            if element.exists { return element }
        }
        return app.cells.matching(focused).firstMatch
    }

    /// Moves the focus up or down until `element` has it, at most `limit` presses.
    func focus(_ element: XCUIElement, limit: Int = 12, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<limit {
            // The expectation looks about once a second: a shorter wait would look only
            // once, possibly before the last press has moved the focus.
            if element.waitForFocus(timeout: 2) { return }
            let focused = focusedElement
            let up = focused.exists && element.exists && element.frame.midY < focused.frame.midY
            remote.press(up ? .up : .down)
        }
        XCTAssertTrue(element.waitForFocus(timeout: 2), "\(element) never took focus", file: file, line: line)
    }

    // MARK: - Sign In

    func signInBar(_ name: String) -> XCUIElement {
        app.navigationBars["Sign In to “\(name)”"]
    }

    var signInConnect: XCUIElement { cell("signIn.connect") }
    var userNameField: XCUIElement { app.textFields["signIn.userName"] }
    var passwordField: XCUIElement { app.secureTextFields["signIn.password"] }
    var keyPasswordField: XCUIElement { app.secureTextFields["signIn.keyPassword"] }
    /// The code field of a profile whose challenge shows the answer while typed.
    var visibleCodeField: XCUIElement { app.textFields["signIn.code"] }
    /// The code field of a profile whose challenge hides the answer.
    var hiddenCodeField: XCUIElement { app.secureTextFields["signIn.code"] }
    var savePasswordSwitch: XCUIElement { app.switches["signIn.savePassword"] }

    /// The text in a field of the Sign In screen; an empty field reports its placeholder as
    /// its value.
    func text(of field: XCUIElement) -> String {
        let value = field.value as? String ?? ""
        return value == field.placeholderValue ? "" : value
    }

    /// Types `text` into `field` of the Sign In screen with the system keyboard, and closes
    /// the keyboard with Menu, which keeps the text. Typed into the element, so that the
    /// test results show a secure field's text redacted.
    func enter(_ text: String, into field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        focus(field, file: file, line: line)
        press(.select)
        let keyboard = app.keyboards.firstMatch
        waitForExistence(keyboard, file: file, line: line)
        field.typeText(text)
        press(.menu)
        wait(keyboard, "exists == false", file: file, line: line)
        waitForFocus(field, file: file, line: line)
    }

    /// Selects Connect on the Sign In screen; Main shows the attempt with the focus on its
    /// main button.
    func connectFromSignIn(file: StaticString = #filePath, line: UInt = #line) {
        focus(signInConnect, file: file, line: line)
        press(.select)
        waitForExistence(primaryAction, file: file, line: line)
        waitForFocus(cell("main.primaryAction"), file: file, line: line)
    }

    // MARK: - Main

    /// Opens the Profile screen of `name` from Main.
    func openProfile(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        focus(cell("main.profile.\(name)"), file: file, line: line)
        press(.select)
        waitForExistence(app.navigationBars[name], file: file, line: line)
        waitForFocus(cell("profile.primaryAction"), file: file, line: line)
    }
}
