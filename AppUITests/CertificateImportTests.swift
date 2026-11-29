// The Certificate row on Review Profile, for profiles sent from the page with a real
// certificate (see TestCertificates.swift), and the same value on the Profile screen once
// the profile is added.

import XCTest

final class CertificateImportTests: UITestCase {
    private var reviewRow: XCUIElement { app.staticTexts["review.certificate"] }

    /// A valid certificate: Review Profile shows until when, and so does the Profile screen
    /// after Add Profile.
    func testValidCertificateOnReviewAndProfile() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.with(certificate: TestCertificates.valid), name: "Home")
        XCTAssertEqual(sent.result.result, "accepted")
        XCTAssertNil(sent.result.signIn)

        waitForExistence(app.navigationBars["Add “Home”?"])
        let value = "Valid until \(day("2125-02-22T12:00:00Z"))"
        waitForExistence(reviewRow)
        XCTAssertEqual(reviewRow.label, value)
        XCTAssertEqual(app.staticTexts["review.signIn"].label, "Certificate")
        waitForFocus(cell("review.add"))
        screenshot("review-certificate")

        press(.select)
        waitForExistence(primaryAction)
        waitForFocus(cell("main.primaryAction"))
        openProfile("Home")
        XCTAssertEqual(app.staticTexts["profile.certificate"].label, value)
    }

    /// A certificate that is not valid yet is accepted; Review Profile shows from when.
    func testNotYetValidCertificateOnReview() throws {
        launch(profiles: [])
        let sent = try sendProfile(TestProfiles.with(certificate: TestCertificates.notYetValid), name: "Future")
        XCTAssertEqual(sent.result.result, "accepted")

        waitForExistence(app.navigationBars["Add “Future”?"])
        waitForExistence(reviewRow)
        XCTAssertEqual(reviewRow.label, "Valid from \(day("2125-03-03T12:00:00Z"))")
        waitForFocus(cell("review.add"))
    }

    /// The day of an ISO 8601 date as the app writes a profile's dates.
    private func day(_ iso: String) -> String {
        ISO8601DateFormatter().date(from: iso)!.formatted(.dateTime.day().month(.wide).year())
    }
}
