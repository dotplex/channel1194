// An opt-in test with a real profile, skipped unless its variables are set. It imports the
// profile through the page's protocol, adds it, connects against the simulator's stand-in
// (which never contacts the server), disconnects and connects a second time, entering what
// the profile asks for.
//
// Variables, given to xcodebuild with the prefix TEST_RUNNER_, which it removes:
//   TEST_RUNNER_REAL_PROFILE=/path/profile.ovpn   the profile; without it the test is skipped
//   TEST_RUNNER_REAL_AUTH_FILE=/path/auth.txt     user name on line 1, password on line 2,
//                                                 for a static challenge the answer on line 3
//   TEST_RUNNER_REAL_KEY_PASSWORD_FILE=/path/key.txt  the private key's password on line 1
//   TEST_RUNNER_REAL_ENTER=page|tv                where the user name and passwords are
//                                                 entered: sent from the page's second step,
//                                                 or typed on the Sign In screen (default tv).
//                                                 The challenge answer is always typed on the
//                                                 Sign In screen.
//
// Nothing from the profile or the files goes into an assertion message or an activity name
// of ours. Passwords are typed into secure fields, which the test results show redacted;
// a user name, and a challenge answer that the profile shows while typed, are typed into
// plain fields, and XCTest names its typing activity with that text. The screenshots show
// the server's name and the user name: keep the result bundle outside the repository.

import XCTest

final class RealProfileTests: UITestCase {
    private static let name = "Real Profile"

    /// The values from the files; nil where a file or a line is missing.
    private struct Values {
        var userName: String?
        var password: String?
        var challengeResponse: String?
        var keyPassword: String?
    }

    /// The fields of the Sign In screen that still need a value.
    private enum Field: String, CaseIterable {
        case userName, password, code, keyPassword
    }

    func testRealProfile() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let profilePath = environment["REAL_PROFILE"], !profilePath.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_REAL_PROFILE to run this test.")
        }
        let enterOnPage: Bool
        switch environment["REAL_ENTER"] ?? "tv" {
        case "tv", "": enterOnPage = false
        case "page": enterOnPage = true
        default:
            XCTFail("TEST_RUNNER_REAL_ENTER must be page or tv.")
            return
        }
        guard let profile = try? String(contentsOfFile: profilePath, encoding: .utf8) else {
            XCTFail("The profile file cannot be read as UTF-8 text.")
            return
        }
        let auth = try lines(of: environment["REAL_AUTH_FILE"], variable: "TEST_RUNNER_REAL_AUTH_FILE")
        let key = try lines(of: environment["REAL_KEY_PASSWORD_FILE"], variable: "TEST_RUNNER_REAL_KEY_PASSWORD_FILE")
        func line(_ lines: [String], _ index: Int) -> String? {
            index < lines.count && !lines[index].isEmpty ? lines[index] : nil
        }
        let values = Values(userName: line(auth, 0), password: line(auth, 1), challengeResponse: line(auth, 2),
                            keyPassword: line(key, 0))

        launch(profiles: [])
        let sent = try sendProfile(profile, name: Self.name)
        XCTAssertEqual(sent.result.result, "accepted",
                       "The profile was refused: \(sent.result.reason ?? sent.result.error ?? "no reason")")
        guard sent.result.result == "accepted" else { return }
        let needs = sent.result.signIn ?? ImportSender.SignInNeeds()
        waitForExistence(app.navigationBars["Add “\(Self.name)”?"])

        if enterOnPage && needs.asksOnPage {
            let userName = needs.userName && needs.fixedUserName == nil ? values.userName : nil
            let password = needs.password && needs.savingAllowed ? values.password : nil
            let keyPassword = needs.keyPassword && needs.savingAllowed ? values.keyPassword : nil
            try require(userName != nil || !(needs.userName && needs.fixedUserName == nil), "the user name (auth file line 1)")
            try require(password != nil || !(needs.password && needs.savingAllowed), "the password (auth file line 2)")
            try require(keyPassword != nil || !(needs.keyPassword && needs.savingAllowed), "the key password file")
            let answer = try sent.sendSignIn(userName: userName, password: password, keyPassword: keyPassword)
            XCTAssertEqual(answer.result, "accepted", "The page's second upload was not taken.")
            wait(app.staticTexts["review.signInHint"], "exists == false")
        }
        screenshot("real-review-profile")

        waitForFocus(cell("review.add"))
        press(.select)
        waitForExistence(primaryAction)
        openProfile(Self.name)
        screenshot("real-profile")
        press(.menu)
        waitForExistence(primaryAction)
        focus(cell("main.primaryAction"))

        // What the first connect asks: everything not sent from the page. The second asks
        // again exactly for what is never saved.
        let unsaved = Set(Field.allCases.filter { field in
            switch field {
            case .userName: false
            case .password: needs.password && !needs.savingAllowed
            case .code: needs.staticChallenge
            case .keyPassword: needs.keyPassword && !needs.savingAllowed
            }
        })
        let sentFromPage = enterOnPage && needs.asksOnPage
        let firstAsks = sentFromPage ? unsaved : Set(Field.allCases.filter { field in
            switch field {
            case .userName: needs.userName && needs.fixedUserName == nil
            case .password: needs.password
            case .code: needs.staticChallenge
            case .keyPassword: needs.keyPassword
            }
        })
        try connect(round: 1, expecting: firstAsks, values: values)
        press(.select)
        waitForStatus("Not Connected")
        try connect(round: 2, expecting: unsaved, values: values)
        press(.select)
        waitForStatus("Not Connected")
    }

    /// Connects from Main; on the Sign In screen checks that exactly `expected` needs a
    /// value, and enters it.
    private func connect(round: Int, expecting expected: Set<Field>, values: Values) throws {
        waitForFocus(cell("main.primaryAction"))
        press(.select)
        let bar = signInBar(Self.name)
        if bar.waitForExistence(timeout: 3) {
            let asked = Set(Field.allCases.filter(needsValue))
            XCTAssertEqual(asked.map(\.rawValue).sorted(), expected.map(\.rawValue).sorted(),
                           "Connect \(round) asked for other fields than expected.")
            screenshot("real-sign-in-\(round)")
            for field in Field.allCases where asked.contains(field) {
                let value: String?
                switch field {
                case .userName: value = values.userName
                case .password: value = values.password
                case .code: value = values.challengeResponse
                case .keyPassword: value = values.keyPassword
                }
                try require(value != nil, "the value for \(field.rawValue)")
                enter(value ?? "", into: element(for: field))
            }
            connectFromSignIn()
        } else {
            XCTAssertTrue(expected.isEmpty, "Connect \(round) did not open Sign In although fields are needed.")
        }
        waitForStatus("Connected", timeout: 30)
        screenshot("real-connected-\(round)")
    }

    private func element(for field: Field) -> XCUIElement {
        switch field {
        case .userName: userNameField
        case .password: passwordField
        case .code: visibleCodeField.exists ? visibleCodeField : hiddenCodeField
        case .keyPassword: keyPasswordField
        }
    }

    /// Whether `field` is on the Sign In screen and still needs a value: an empty user name,
    /// a password field without a saved password, or the code field.
    private func needsValue(_ field: Field) -> Bool {
        let element = element(for: field)
        guard element.exists else { return false }
        switch field {
        case .userName: return text(of: element).isEmpty
        case .password, .keyPassword: return element.placeholderValue != "Saved"
        case .code: return true
        }
    }

    /// The lines of the file at `path`; none without a path.
    private func lines(of path: String?, variable: String) throws -> [String] {
        guard let path, !path.isEmpty else { return [] }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw Failure(description: "The file of \(variable) cannot be read as UTF-8 text.")
        }
        return text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    private func require(_ condition: Bool, _ what: String) throws {
        if !condition { throw Failure(description: "The test needs \(what), which is not given.") }
    }

    private struct Failure: Error, CustomStringConvertible {
        var description: String
    }
}
