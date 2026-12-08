// Steps shared by the import, download and sign-in tests: reaching the Add OpenVPN Profile
// page and its two screens, sending a profile as the page would, moving the focus to an
// element, typing into a field with the system keyboard, and opening a profile from Main.

import XCTest

@MainActor
extension UITestCase {
    // MARK: - Add OpenVPN Profile

    static let addOptionsTitle = "Add OpenVPN Profile"
    static let sendTitle = "Send from iPhone or Computer"
    static let downloadTitle = "Download Profile"

    var addOptionsBar: XCUIElement { app.navigationBars[Self.addOptionsTitle] }
    var sendBar: XCUIElement { app.navigationBars[Self.sendTitle] }
    var downloadBar: XCUIElement { app.navigationBars[Self.downloadTitle] }

    /// From Main to the Add OpenVPN Profile page, with the focus on its first row. Without
    /// profiles the focus starts on Add OpenVPN Profile; with profiles it is moved down to
    /// "Add Profile…" first.
    func openAddOptions(file: StaticString = #filePath, line: UInt = #line) {
        focus(cell("main.addProfile"), file: file, line: line)
        press(.select)
        waitForExistence(addOptionsBar, file: file, line: line)
        waitForFocus(cell("addOptions.send"), file: file, line: line)
    }

    // MARK: - Send from iPhone or Computer

    var addressText: XCUIElement { app.staticTexts["addProfile.address"] }
    var codeText: XCUIElement { app.staticTexts["addProfile.code"] }

    /// The code on screen, without its space.
    var shownCode: String { codeText.label.replacingOccurrences(of: " ", with: "") }

    /// From Main, or from the Add OpenVPN Profile page, to a waiting Send from iPhone or
    /// Computer screen; returns the sender for the address on screen.
    @discardableResult
    func openSendProfile(file: StaticString = #filePath, line: UInt = #line) throws -> ImportSender {
        if !addOptionsBar.exists { openAddOptions(file: file, line: line) }
        focus(cell("addOptions.send"), file: file, line: line)
        press(.select)
        waitForExistence(sendBar, file: file, line: line)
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

    /// From Main: opens Send from iPhone or Computer and sends `profile` under `name`.
    func sendProfile(_ profile: String, name: String, file: StaticString = #filePath,
                     line: UInt = #line) throws -> SentProfile {
        let sender = try openSendProfile(file: file, line: line)
        let key = try XCTUnwrap(sender.fetchPublicKey(), file: file, line: line)
        let code = shownCode
        let result = try sender.send(profile, typedName: name, code: code, publicKey: key)
        return SentProfile(sender: sender, publicKey: key, code: code, result: result)
    }

    // MARK: - Download Profile

    var downloadField: XCUIElement { app.textFields["download.address"] }
    var downloadButton: XCUIElement { cell("download.download") }
    var downloadFailure: XCUIElement { app.staticTexts["download.failure"] }

    /// From Main, or from the Add OpenVPN Profile page, to an empty Download Profile screen
    /// with the focus on the address field.
    func openDownloadProfile(file: StaticString = #filePath, line: UInt = #line) {
        if !addOptionsBar.exists { openAddOptions(file: file, line: line) }
        focus(cell("addOptions.download"), file: file, line: line)
        press(.select)
        waitForExistence(downloadBar, file: file, line: line)
        waitForFocus(downloadField, file: file, line: line)
    }

    /// Types `address` into the empty address field and downloads it with the remote:
    /// closing the keyboard puts the focus on Download, which is then selected.
    func download(_ address: String, file: StaticString = #filePath, line: UInt = #line) {
        typeAddress(address, file: file, line: line)
        waitForFocus(downloadButton, file: file, line: line)
        press(.select)
    }

    /// Types `address` after the text in the address field with the system keyboard, and
    /// closes the keyboard with Menu, which keeps the text. `deleting` characters are deleted
    /// first.
    func typeAddress(_ address: String, deleting: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
        focus(downloadField, file: file, line: line)
        press(.select)
        let keyboard = app.keyboards.firstMatch
        waitForExistence(keyboard, file: file, line: line)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: deleting) + address)
        press(.menu)
        wait(keyboard, "exists == false", file: file, line: line)
    }

    /// The text in the address field; an empty field reports its placeholder as its value.
    var typedAddress: String { text(of: downloadField) }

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
