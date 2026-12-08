// An opt-in test of a download over the real network, skipped unless its variable is set.
// The app runs in its test mode, so profiles and tunnel are the stand-ins, but the download
// goes to the given address. It types the address with the remote, downloads, adds the
// profile and checks that Main shows it.
//
// Variable, given to xcodebuild with the prefix TEST_RUNNER_, which it removes:
//   TEST_RUNNER_REAL_DOWNLOAD_ADDRESS=example.com/home.ovpn
//                                  the address to type; without it the test is skipped
//
// XCTest names its typing activity with the typed text, and the screenshots show the
// address, the server's name and the profile's name: keep the result bundle outside the
// repository.

import XCTest

final class RealDownloadTests: UITestCase {
    func testRealDownload() throws {
        guard let address = ProcessInfo.processInfo.environment["REAL_DOWNLOAD_ADDRESS"], !address.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_REAL_DOWNLOAD_ADDRESS to run this test.")
        }
        launch(profiles: [], arguments: ["--test-download-real"])
        waitForStatus("No Profile Yet")
        openDownloadProfile()
        typeAddress(address)
        waitForFocus(downloadButton)
        screenshot("real-download-address")
        press(.select)

        // The download may take up to its whole timeout of 30 seconds.
        let review = app.buttons["review.add"]
        let failure = downloadFailure
        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in review.exists || failure.exists }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [arrived], timeout: 40), .completed, "The download did not end.")
        XCTAssertFalse(failure.exists, "The download failed: \(failure.exists ? failure.label : "")")
        guard review.exists else { return }
        waitForFocus(cell("review.add"))
        screenshot("real-download-review")

        press(.select)
        waitForExistence(primaryAction)
        waitForStatus("Not Connected")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'main.profile.'")).firstMatch
        waitForExistence(row)
        waitForFocus(cell("main.primaryAction"))
        screenshot("real-download-main")
    }
}
