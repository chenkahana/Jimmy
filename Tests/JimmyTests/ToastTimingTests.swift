import XCTest
@testable import Jimmy

/// The toast follows the approved timing: a blink in, two seconds on screen, a slower fade out.
@MainActor
final class ToastTimingTests: XCTestCase {
    func testTimingMatchesTheApprovedValues() {
        XCTAssertEqual(ToastTiming.appear, 0.14, accuracy: 0.0001)
        XCTAssertEqual(ToastTiming.hold, 2.0, accuracy: 0.0001)
        XCTAssertEqual(ToastTiming.disappear, 0.35, accuracy: 0.0001)
    }

    func testOutIsSlowerThanIn() {
        XCTAssertGreaterThan(ToastTiming.disappear, ToastTiming.appear)
    }

    func testAShowReplacesTheMessageAndClearsAfterTheHold() async throws {
        let center = ToastCenter.shared
        center.show("Link copied")
        XCTAssertEqual(center.message, "Link copied")
        center.show("Following Show")
        XCTAssertEqual(center.message, "Following Show")
        try await Task.sleep(for: .seconds(ToastTiming.hold + 0.5))
        XCTAssertNil(center.message)
    }
}
