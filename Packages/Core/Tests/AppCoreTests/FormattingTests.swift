import Foundation
import XCTest

@testable import AppCore

final class FormattingTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    func testDuration() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(Formatting.duration(from: start, to: start.addingTimeInterval(6150), locale: english), "1 hr 42 min")
        XCTAssertEqual(Formatting.duration(from: start, to: start.addingTimeInterval(42), locale: english), "42 sec")
        XCTAssertEqual(Formatting.duration(from: start, to: start.addingTimeInterval(300), locale: english), "5 min")
        XCTAssertEqual(Formatting.duration(from: start, to: start.addingTimeInterval(-5), locale: english), "0 sec")
        XCTAssertEqual(Formatting.duration(from: start, to: start.addingTimeInterval(7200), locale: english), "2 hr")
    }

    func testByteCount() {
        XCTAssertEqual(Formatting.byteCount(1_234_567_890, locale: english), "1.23 GB")
        XCTAssertEqual(Formatting.byteCount(48_000_000, locale: english), "48 MB")
        XCTAssertEqual(Formatting.byteCount(-3, locale: english), "0 bytes")
        XCTAssertEqual(Formatting.byteCount(1_234_567_890, locale: Locale(identifier: "de_DE")), "1,23\u{A0}GB")
    }

    func testPortAndProtocol() {
        XCTAssertEqual(Formatting.portAndProtocol(port: 1194, transportProtocol: "UDP", locale: english), "1194, UDP")
        XCTAssertEqual(Formatting.portAndProtocol(port: 44300, transportProtocol: "TCP", locale: english), "44300, TCP")
    }
}
