import XCTest

final class NaturalQueueEndTests: XCTestCase {
    @MainActor func testNaturalEndStartsAndAdvancesTheNextRealAudioInForeground() throws {
        try verifyNaturalHandoff(fixture: "natural-queue-end", background: false)
    }

    @MainActor func testNaturalEndStartsAndAdvancesTheNextRealAudioWhileBackgrounded() throws {
        try verifyNaturalHandoff(fixture: "natural-queue-end", background: true)
    }

    @MainActor func testNaturalEndContinuesPastAQueueEntryWithoutAudio() throws {
        try verifyNaturalHandoff(fixture: "natural-queue-end-no-media", background: false)
    }

    @MainActor private func verifyNaturalHandoff(fixture: String, background: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)"]
        app.launchEnvironment = ["JIMMY_DEMO_DB_ID": "natural-queue-end-\(UUID())", "JIMMY_DEMO_FIXTURE": fixture,
                                 "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"]
        app.launch()
        let first = row("First finite episode", in: app)
        let second = row("Second playable episode", in: app)
        let third = row("Third playable episode", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(second.exists && third.exists, app.debugDescription)
        let firstPlay = try playButton(first, in: app)
        let secondPlay = try playButton(second, in: app)
        firstPlay.tap()
        expectation(for: NSPredicate(format: "label == %@", "Pause"), evaluatedWith: firstPlay)
        waitForExpectations(timeout: 7)
        if background {
            XCUIDevice.shared.press(.home)
            let awayUntil = Date().addingTimeInterval(27)
            RunLoop.current.run(until: awayUntil)
            app.activate()
        }
        expectation(for: NSPredicate(format: "label == %@", "Pause"), evaluatedWith: secondPlay)
        waitForExpectations(timeout: background ? 6 : 28)
        XCTAssertFalse(first.exists, "The completed episode must leave the Queue")
        XCTAssertTrue(third.exists, "The next remaining row must not be removed")
        if fixture.hasSuffix("-no-media") {
            XCTAssertTrue(row("Feed entry without audio", in: app).exists, "Skipping is not marking unavailable media played")
        }
        capture("01 Queue after natural finish", app)
        app.buttons["now-playing.open"].tap()
        let slider = app.sliders["Playback position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 8), app.debugDescription)
        let before = try elapsed(slider)
        if background { XCTAssertGreaterThanOrEqual(before, 5, "Second audio must have played before foregrounding") }
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline {
            if try elapsed(slider) > before + 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let later = try elapsed(slider)
        XCTAssertGreaterThan(later, before + 1, "The next item's real playback clock must advance, not just show Pause")
        print("JIMMY_NATURAL_END fixture=\(fixture) background=\(background) next_position_initial=\(before) next_position_later=\(later)")
        capture("02 Real advance in the next episode", app)
    }

    @MainActor private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "episode.row.", title)).firstMatch
    }

    @MainActor private func playButton(_ row: XCUIElement, in app: XCUIApplication) throws -> XCUIElement {
        let id = try XCTUnwrap(row.identifier.split(separator: ".").last)
        return app.buttons["queue.play.\(id)"]
    }

    @MainActor private func elapsed(_ slider: XCUIElement) throws -> Int {
        let value = try XCTUnwrap(slider.value as? String)
        let first = try XCTUnwrap(value.components(separatedBy: " of ").first)
        return try first.split(separator: ":").reduce(0) { try $0 * 60 + XCTUnwrap(Int($1)) }
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let still = XCTAttachment(screenshot: app.screenshot()); still.name = name; still.lifetime = .keepAlways
        add(still)
    }
}
