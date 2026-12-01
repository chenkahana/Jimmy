import XCTest
@testable import Jimmy

/// The release decision for the panel's drag: distance, flick speed, and the exit time.
@MainActor
final class BottomPanelDismissRuleTests: XCTestCase {
    func testALongSlowDragCloses() {
        XCTAssertTrue(BottomPanelDismissRule.shouldDismiss(translation: 120, velocity: 50))
    }

    func testAShortSlowDragStaysOpen() {
        XCTAssertFalse(BottomPanelDismissRule.shouldDismiss(translation: 40, velocity: 100))
    }

    func testAShortFastFlickCloses() {
        XCTAssertTrue(BottomPanelDismissRule.shouldDismiss(translation: 30, velocity: 1_200))
    }

    func testATinyFastTwitchStaysOpen() {
        XCTAssertFalse(BottomPanelDismissRule.shouldDismiss(translation: 5, velocity: 2_000))
    }

    func testALongDragReleasedWithAnUpwardFlickStaysOpen() {
        XCTAssertFalse(BottomPanelDismissRule.shouldDismiss(translation: 120, velocity: -900))
    }

    func testAnUpwardDragNeverCloses() {
        XCTAssertFalse(BottomPanelDismissRule.shouldDismiss(translation: -60, velocity: 1_500))
    }

    func testExitDurationFollowsTheFlickSpeedWithinBounds() {
        XCTAssertEqual(BottomPanelDismissRule.exitDuration(remaining: 600, velocity: 4_000), 0.15, accuracy: 0.001)
        XCTAssertEqual(BottomPanelDismissRule.exitDuration(remaining: 600, velocity: 100_000), 0.12, accuracy: 0.001)
        XCTAssertEqual(BottomPanelDismissRule.exitDuration(remaining: 600, velocity: 500), 0.28, accuracy: 0.001)
        XCTAssertEqual(BottomPanelDismissRule.exitDuration(remaining: 600, velocity: 0), 0.28, accuracy: 0.001)
    }

    func testProgressIsClamped() {
        XCTAssertEqual(BottomPanelDismissRule.progress(drag: -20, travel: 800), 0)
        XCTAssertEqual(BottomPanelDismissRule.progress(drag: 400, travel: 800), 0.5, accuracy: 0.001)
        XCTAssertEqual(BottomPanelDismissRule.progress(drag: 2_000, travel: 800), 1)
        XCTAssertEqual(BottomPanelDismissRule.progress(drag: 10, travel: 0), 0)
    }
}
