import XCTest
@testable import Jimmy

final class SpinnerDelayTests: XCTestCase {
    func testDelayIsShortButSkipsFastLoads() {
        // Rule 18: a fast load (under about a quarter second) never shows a spinner,
        // and a slow one shows it soon enough to not look frozen.
        XCTAssertGreaterThanOrEqual(SpinnerDelay.seconds, 0.2)
        XCTAssertLessThanOrEqual(SpinnerDelay.seconds, 0.3)
    }
}
