import CoreGraphics
import XCTest

final class QueueInteractionTests: XCTestCase {
    @MainActor
    func testHoldDragAndEllipsisStaySeparate() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "playback-queue-ui-\(UUID())",
            "JIMMY_DEMO_FIXTURE": "playback-queue",
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"
        ]
        app.launch()

        let first = row("The first light", in: app)
        let second = row("Under the canopy", in: app)
        let third = row("Across the ridgeline", in: app)
        let menu = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "queue.more.", "More actions for The first light")).firstMatch
        let moveToEnd = app.buttons["Move to End"]
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(third.isHittable)
        XCTAssertTrue(menu.isHittable)
        XCTAssertGreaterThan(menu.frame.midX, first.frame.midX)
        assertOrder(first, second, third)
        capture("01-Queue before drag", in: app)

        // Hold still well past the old menu delay. It must not open a menu, navigate, or move the row.
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45)).press(forDuration: 1.25)
        XCTAssertFalse(moveToEnd.exists)
        assertOrder(first, second, third)

        // Hold at the same point before moving; drag across the third midpoint, then release.
        let start = first.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
        let end = third.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.85))
        start.press(forDuration: 0.9, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.55)
        assertOrder(second, third, first)
        XCTAssertFalse(moveToEnd.exists)
        capture("02-Queue after drag", in: app)

        // Relaunch on the same disposable database, not merely the same visible SwiftUI state.
        app.terminate()
        app.launch()
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        assertOrder(second, third, first)

        menu.tap()
        XCTAssertTrue(moveToEnd.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Remove from Queue"].exists)
        capture("03-Ellipsis menu", in: app)
        app.buttons["Mark Played"].tap()
        let played = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@ AND label CONTAINS %@", "episode.row.", "The first light", "Played")).firstMatch
        XCTAssertTrue(played.waitForExistence(timeout: 5))
        assertOrder(second, third, first)

        // The default short scroll gesture must not lift a card or reveal the menu.
        third.swipeUp(velocity: .fast)
        XCTAssertTrue(row("The long way home", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(moveToEnd.exists)
    }

    @MainActor
    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "episode.row.", title)).firstMatch
    }

    @MainActor
    private func assertOrder(_ first: XCUIElement, _ second: XCUIElement, _ third: XCUIElement,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(first.waitForExistence(timeout: 5) && second.exists && third.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertLessThan(first.frame.midY, second.frame.midY, file: file, line: line)
        XCTAssertLessThan(second.frame.midY, third.frame.midY, file: file, line: line)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
