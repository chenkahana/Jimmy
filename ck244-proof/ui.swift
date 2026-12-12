import XCTest

final class MotionCases: XCTestCase {
    @MainActor private func setReduceMotion(_ enabled: Bool) throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        var accessibility = settings.cells.containing(.staticText, identifier: "Accessibility").firstMatch
        for _ in 0..<4 where !accessibility.isHittable { settings.swipeUp() }
        if !accessibility.exists { accessibility = settings.cells["Accessibility"] }
        XCTAssertTrue(accessibility.waitForExistence(timeout: 8))
        accessibility.tap()
        var motion = settings.cells.containing(.staticText, identifier: "Motion").firstMatch
        for _ in 0..<3 where !motion.isHittable { settings.swipeUp() }
        if !motion.exists { motion = settings.cells["Motion"] }
        XCTAssertTrue(motion.waitForExistence(timeout: 8))
        motion.tap()
        let toggle = settings.switches["Reduce Motion"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        let desired = enabled ? "1" : "0"
        // This Settings switch exposes the whole row as its accessibility frame.
        // Hit the right-hand switch, not the center of the text row.
        for _ in 0..<2 where (toggle.value as? String) != desired {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            let expected = NSPredicate(format: "value == %@", desired)
            let settled = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: toggle)], timeout: 3)
            if settled == .completed { break }
        }
        guard (toggle.value as? String) == desired else {
            XCTFail("Settings could not set Reduce Motion to " + desired + ": " + settings.debugDescription)
            throw NSError(domain: "CK244.ReduceMotion", code: 1)
        }
        settings.terminate()
    }

    @MainActor private func app(_ mode: String, current: String?) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.chenkahana.Jimmy")
        app.launchArguments = ["-demoLibrary"]
        app.launchEnvironment = ["CK244_MODE": mode, "JIMMY_DEMO_DB_ID": UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.buttons["ck244.row.Birch"].waitForExistence(timeout: 20), app.debugDescription)
        if let current { verifyMini(app, current) }
        else { XCTAssertFalse(app.buttons["ck244.mini"].exists) }
        return app
    }

    @MainActor private func verifyMini(_ app: XCUIApplication, _ episode: String) {
        let mini = app.buttons["ck244.mini"]
        let hit = NSPredicate(format: "exists == true AND label CONTAINS %@", episode)
        let test = XCTNSPredicateExpectation(predicate: hit, object: mini)
        XCTAssertEqual(XCTWaiter.wait(for: [test], timeout: 12), .completed, app.debugDescription)
    }

    @MainActor private func coordinate(_ app: XCUIApplication, _ episode: String) throws -> XCUICoordinate {
        let button = app.buttons["ck244.play." + episode]
        if button.isHittable { return button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }
        let row = app.buttons["ck244.row." + episode]
        XCTAssertTrue(row.isHittable, app.debugDescription)
        let window = app.windows.firstMatch
        let frame = row.frame
        return window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: window.frame.width - 39, dy: frame.midY - window.frame.minY))
    }

    @MainActor func testHandoff() throws {
        let app = app("handoff", current: "Alder")
        for _ in 0..<8 {
            for next in ["Birch", "Alder"] {
                try coordinate(app, next).tap()
                verifyMini(app, next)
            }
        }
        let mini = app.buttons["ck244.mini"]
        mini.tap()
        XCTAssertTrue(app.staticTexts["Alder"].firstMatch.waitForExistence(timeout: 6))
        app.swipeDown()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 6))
        verifyMini(app, "Alder")
    }

    @MainActor func testFirstPlay() throws {
        let app = app("first-play", current: nil)
        try coordinate(app, "Birch").tap()
        verifyMini(app, "Birch")
    }

    @MainActor func testRapid() throws {
        let app = app("rapid", current: "Alder")
        let birch = try coordinate(app, "Birch")
        let cedar = try coordinate(app, "Cedar")
        let issue = CK244RapidPairError(birch.screenPoint, cedar.screenPoint)
        XCTAssertNil(issue, issue ?? "")
        guard issue == nil else { return }
        verifyMini(app, "Cedar")
    }

    @MainActor func testInvalidAnchor() throws {
        let app = app("invalid-anchor", current: "Alder")
        try coordinate(app, "Birch").tap()
        verifyMini(app, "Birch")
    }

    @MainActor func testReduceMotion() throws {
        try setReduceMotion(true)
        defer { try? setReduceMotion(false) }
        let app = app("reduce-motion", current: "Alder")
        try coordinate(app, "Birch").tap()
        verifyMini(app, "Birch")
    }
}
