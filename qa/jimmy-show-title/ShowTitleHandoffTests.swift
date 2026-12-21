import CoreGraphics
import XCTest

final class ShowTitleHandoffTests: XCTestCase {
    @MainActor func testShowTitleSlidesIntoBarAndReturnsOnReverseScroll() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "show-title-motion-\(UUID())",
            "JIMMY_DEMO_FIXTURE": "playback-queue-active",
            "JIMMY_DEMO_QUEUE_PLAY_ON_LAUNCH": "1",
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://library"
        ]
        app.launch()
        let show = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Field Notes")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 15), app.debugDescription)
        show.tap()
        let hero = app.staticTexts["podcast.title.hero"]
        let compact = app.staticTexts["podcast.title.compact"]
        let filter = app.buttons["Filter and Sort"]
        let mini = app.buttons["now-playing.open"]
        XCTAssertTrue(hero.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(compact.exists)
        XCTAssertTrue(filter.exists)
        XCTAssertTrue(mini.exists)
        let filterFrame = filter.frame
        let before = hero.frame
        capture("01 Expanded show header", app)

        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.72))
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.25))
        lower.press(forDuration: 0.08, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0)
        if !compact.exists {
            lower.press(forDuration: 0.08, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(compact.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(compact.label, "Field Notes")
        XCTAssertFalse(hero.exists, "Only one show heading is exposed at a time")
        XCTAssertLessThan(compact.frame.midY, before.midY - 70)
        XCTAssertEqual(compact.frame.midY, filterFrame.midY, accuracy: 14)
        XCTAssertEqual(filter.frame.midX, filterFrame.midX, accuracy: 2)
        XCTAssertTrue(mini.exists, "Heading handoff must not hide the mini-player")
        capture("02 Compact bar title", app)

        upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0)
        if !hero.exists {
            upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(hero.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(compact.exists)
        XCTAssertTrue(mini.exists)
        XCTAssertTrue(filter.exists)
        capture("03 Reverse scroll restores hero heading", app)
        print("JIMMY_SHOW_TITLE_PROOF initial_hero=true compact_toolbar=true reverse_hero=true filter_stable=true miniplayer_exists=true")
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
