import CoreGraphics
import Darwin
import XCTest

final class NaturalQueueEndTests: XCTestCase {
    @MainActor func testNaturalEndWithVerifiablyLockedSimulator() throws {
        try verifyLockedHandoff(fixture: "natural-queue-end")
    }

    @MainActor func testNaturalEndPastUnavailableAudioWithVerifiablyLockedSimulator() throws {
        try verifyLockedHandoff(fixture: "natural-queue-end-no-media")
    }

    @MainActor func testStreamedNaturalEndWithVerifiablyLockedSimulator() throws {
        try verifyLockedHandoff(fixture: "natural-queue-end-stream")
    }

    @MainActor private func verifyLockedHandoff(fixture: String) throws {
#if targetEnvironment(simulator)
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
        try pressSimulatorLockButton()
        try waitForSpringBoardLockValue(locked: true)
        let lockedFor: TimeInterval = fixture.hasSuffix("-stream") ? 57 : 29
        let lockedAt = Date().timeIntervalSince1970
        print("JIMMY_PROOF_LOCKED_AT \(lockedAt)")
        var readings = 0
        let until = Date().addingTimeInterval(lockedFor)
        while Date() < until {
            XCTAssertNotEqual(try springBoardState("com.apple.springboard.lockstate"), 0,
                              "SpringBoard must remain locked across the natural end")
            readings += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertGreaterThanOrEqual(readings, 30)
        print("JIMMY_LOCK_PROOF fixture=\(fixture) checked=\(readings) remained_locked_seconds=\(lockedFor)")
        if try springBoardState("com.apple.springboard.hasBlankedScreen") != 0 {
            try pressSimulatorLockButton()
        }
        if try springBoardState("com.apple.springboard.lockstate") != 0 {
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            let end = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        try waitForSpringBoardLockValue(locked: false)
        let unlockedAt = Date()
        print("JIMMY_PROOF_UNLOCKED_AT \(unlockedAt.timeIntervalSince1970)")
        app.activate()
        expectation(for: NSPredicate(format: "label == %@", "Pause"), evaluatedWith: secondPlay)
        waitForExpectations(timeout: 6)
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
        let readAt = Date()
        let sinceUnlock = readAt.timeIntervalSince(unlockedAt)
        print("JIMMY_PROOF_NEXT_READ \(readAt.timeIntervalSince1970) \(before)")
        let resumeOffset = fixture.hasSuffix("-stream") ? 24 : 0
        XCTAssertGreaterThanOrEqual(before - resumeOffset, 5, "Second audio must have played before unlocking")
        XCTAssertGreaterThan(Double(before - resumeOffset), sinceUnlock + 1,
                             "Next episode accumulated more audio time than the whole unlocked interval")
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline {
            if try elapsed(slider) > before + 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let later = try elapsed(slider)
        XCTAssertGreaterThan(later, before + 1, "The next item's real playback clock must advance, not just show Pause")
        print("JIMMY_NATURAL_END fixture=\(fixture) locked=true saved_resume_offset=\(resumeOffset) next_position_initial=\(before) next_position_later=\(later) unlock_to_read_seconds=\(sinceUnlock)")
        capture("02 Real advance in the next episode", app)
#else
        throw XCTSkip("Only an isolated iOS simulator may be locked in this proof")
#endif
    }

    @MainActor private func pressSimulatorLockButton() throws {
        let device = XCUIDevice.shared
        let selector = NSSelectorFromString("pressLockButton")
        guard device.responds(to: selector) else {
            XCTFail("This XCTest runtime cannot press the actual simulator lock button")
            throw CocoaError(.featureUnsupported)
        }
        _ = device.perform(selector)
    }

    private func springBoardState(_ name: String) throws -> UInt64 {
        var token: Int32 = 0
        guard notify_register_check(name, &token) == NOTIFY_STATUS_OK else {
            XCTFail("Could not register SpringBoard state check: \(name)")
            throw CocoaError(.featureUnsupported)
        }
        defer { notify_cancel(token) }
        var value: UInt64 = 0
        guard notify_get_state(token, &value) == NOTIFY_STATUS_OK else {
            XCTFail("Could not read SpringBoard state: \(name)")
            throw CocoaError(.featureUnsupported)
        }
        return value
    }

    @MainActor private func waitForSpringBoardLockValue(locked: Bool) throws {
        let deadline = Date().addingTimeInterval(7)
        repeat {
            if try (springBoardState("com.apple.springboard.lockstate") != 0) == locked { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        XCTFail("Actual simulator lock state did not become \(locked)")
        throw CocoaError(.featureUnsupported)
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
