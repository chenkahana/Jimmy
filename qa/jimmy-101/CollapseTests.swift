import CoreGraphics
import XCTest

final class CollapseTests: XCTestCase {
    @MainActor
    func testInteractiveDismissCancelCommitAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)"]
        app.launchEnvironment = ["JIMMY_DEMO_DB_ID": "collapse-\(UUID())", "JIMMY_DEMO_FIXTURE": "playback-queue-active",
                                 "JIMMY_DEMO_COLOR_SCHEME": "dark", "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "episode.row.", "מסע בעקבות האור הראשון")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 18), app.debugDescription)
        let play = app.buttons["queue.play." + (row.identifier.split(separator: ".").last.map(String.init) ?? "")]
        XCTAssertTrue(play.exists, app.debugDescription)
        play.tap()
        expectation(for: NSPredicate(format: "label == %@", "Pause"), evaluatedWith: play)
        waitForExpectations(timeout: 8)
        play.tap()
        expectation(for: NSPredicate(format: "label == %@", "Play"), evaluatedWith: play)
        waitForExpectations(timeout: 8)
        let mini = app.buttons["now-playing.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 8), app.debugDescription)
        let miniBefore = mini.frame
        capture("01 Mini player before", app)
        mini.tap()
        let close = app.buttons["Close Now Playing"]
        let slider = app.sliders["Playback position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 8), app.debugDescription)
        let position = slider.value as? String
        capture("02 Expanded player", app)

        // A short, slow pull and hold should cancel, leaving the expanded screen up.
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.21))
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.27))
        from.press(forDuration: 0.12, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.30)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, position)
        capture("03 Short swipe returned to expanded", app)

        // Continue far enough to commit, then reopen from the same accessory.
        let long = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.87))
        from.press(forDuration: 0.12, thenDragTo: long, withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertTrue(mini.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        XCTAssertEqual(mini.frame.minY, miniBefore.minY, accuracy: 2)
        capture("04 Committed swipe landed on mini player", app)
        mini.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertEqual(slider.value as? String, position)
        close.tap()
        XCTAssertTrue(mini.waitForExistence(timeout: 8))
        XCTAssertEqual(mini.frame.minY, miniBefore.minY, accuracy: 2)
        capture("05 Explicit close also landed on mini player", app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let still = XCTAttachment(screenshot: app.screenshot()); still.name = name; still.lifetime = .keepAlways
        add(still)
    }
}
