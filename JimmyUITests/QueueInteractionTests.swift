import CoreGraphics
import UIKit
import XCTest

final class QueueInteractionTests: XCTestCase {
    private let hebrewFirst = "מסע בעקבות האור הראשון | סיפורים מהדרך"
    private let hebrewSecond = "לילה במדבר | קולות ורגעים מתחת לכוכבים"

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
        capture("01 Mini player before", in: app)
        mini.tap()
        let close = app.buttons["Close Now Playing"]
        let slider = app.sliders["Playback position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 8), app.debugDescription)
        let position = slider.value as? String
        capture("02 Expanded player", in: app)

        // A short, slow pull and hold should cancel, leaving the expanded screen up.
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.21))
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.27))
        from.press(forDuration: 0.12, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.30)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, position)
        capture("03 Short swipe returned to expanded", in: app)

        // Continue far enough to commit, then reopen from the same accessory.
        let long = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.87))
        from.press(forDuration: 0.12, thenDragTo: long, withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertTrue(mini.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        XCTAssertEqual(mini.frame.minY, miniBefore.minY, accuracy: 2)
        capture("04 Committed swipe landed on mini player", in: app)
        mini.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertEqual(slider.value as? String, position)
        close.tap()
        XCTAssertTrue(mini.waitForExistence(timeout: 8))
        XCTAssertEqual(mini.frame.minY, miniBefore.minY, accuracy: 2)
        capture("05 Explicit close also landed on mini player", in: app)
    }

    @MainActor
    func testHoldDragAndEllipsisStaySeparate() throws {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue")

        let first = row("The first light", in: app)
        let second = row("Under the canopy", in: app)
        let third = row("Across the ridgeline", in: app)
        let moveToEnd = app.buttons["Move to End"]
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        let id = try XCTUnwrap(first.identifier.split(separator: ".").last.map(String.init))
        let menu = app.buttons["queue.more.\(id)"]
        XCTAssertTrue(third.isHittable)
        assertStack(play: app.buttons["queue.play.\(id)"], more: menu, beside: first)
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
    func testNowPlayingCardReordersWithoutInterruptingPlayback() throws {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue-active")
        let active = row(hebrewFirst, in: app)
        let second = row(hebrewSecond, in: app)
        let third = row("Across the ridgeline", in: app)
        XCTAssertTrue(active.waitForExistence(timeout: 15), app.debugDescription)
        let id = try XCTUnwrap(active.identifier.split(separator: ".").last.map(String.init))
        let playbackButton = app.buttons["queue.play.\(id)"]
        let more = app.buttons["queue.more.\(id)"]
        let moveToEnd = app.buttons["Move to End"]
        XCTAssertTrue(app.staticTexts["Up Next"].exists)
        assertStack(play: playbackButton, more: more, beside: active)
        capture("04-Hebrew Up Next before playback", in: app)
        playbackButton.tap()
        XCTAssertTrue(app.staticTexts["Now Playing"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(playbackButton.label, "Pause")
        XCTAssertTrue(active.label.contains("Playing"))
        assertStack(play: playbackButton, more: more, beside: active)
        let secondID = try XCTUnwrap(second.identifier.split(separator: ".").last.map(String.init))
        assertStack(play: app.buttons["queue.play.\(secondID)"], more: app.buttons["queue.more.\(secondID)"], beside: second)
        assertOrder(active, second, third)
        capture("05-Hebrew Now Playing and Up Next", in: app)

        let before = try elapsedTime(in: app, nowPlayingStill: "Dark expanded Now Playing")
        XCTAssertGreaterThanOrEqual(before, 65, "The fixture resumed from saved progress")

        let start = active.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
        let end = third.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.85))
        start.press(forDuration: 0.9, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.55)
        assertOrder(second, third, active)
        XCTAssertFalse(moveToEnd.exists)
        XCTAssertEqual(playbackButton.label, "Pause")
        XCTAssertTrue(active.label.contains("Playing"))
        capture("06-Now Playing after drag", in: app)
        let after = try elapsedTime(in: app)
        XCTAssertGreaterThan(after, before, "Elapsed playback must advance across the drag, not pause or jerk back")
        assertOrder(second, third, active)

        more.tap()
        XCTAssertTrue(moveToEnd.waitForExistence(timeout: 5), app.debugDescription)
        capture("07-Now Playing ellipsis menu", in: app)
        let menuPause = app.buttons["queue.menu-play.\(id)"]
        XCTAssertEqual(menuPause.label, "Pause")
        menuPause.tap()
        let paused = NSPredicate(format: "label == %@", "Play")
        expectation(for: paused, evaluatedWith: playbackButton)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(active.label.contains("Paused"))
        assertOrder(second, third, active)
    }

    @MainActor
    func testLightQueueCardAppearance() throws {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue-active", colorScheme: "light")
        let active = row(hebrewFirst, in: app)
        XCTAssertTrue(active.waitForExistence(timeout: 15), app.debugDescription)
        let id = try XCTUnwrap(active.identifier.split(separator: ".").last.map(String.init))
        let play = app.buttons["queue.play.\(id)"]
        let more = app.buttons["queue.more.\(id)"]
        assertStack(play: play, more: more, beside: active)
        play.tap()
        XCTAssertTrue(app.staticTexts["Now Playing"].waitForExistence(timeout: 8), app.debugDescription)
        let second = row(hebrewSecond, in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        assertStack(play: play, more: more, beside: active)
        XCTAssertEqual(play.label, "Pause")
        capture("08-Hebrew light Now Playing and Up Next", in: app)
        _ = try elapsedTime(in: app, nowPlayingStill: "Light expanded Now Playing")
    }

    @MainActor
    func testShortLongAndHebrewTitlesKeepTheSameQueueGeometry() throws {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue-layout")
        let rtl = row("מסע בעקבות האור הראשון", in: app)
        let short = row("Hi", in: app)
        let long = row("The very long Queue title", in: app)
        XCTAssertTrue(rtl.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(short.isHittable && long.isHittable)
        XCTAssertTrue(rtl.label.contains("פרק 108"), "The full title must remain available to VoiceOver")
        XCTAssertTrue(long.label.contains("still keeps everything centered"))
        XCTAssertEqual(rtl.frame.height, short.frame.height, accuracy: 1)
        XCTAssertEqual(long.frame.height, short.frame.height, accuracy: 1)
        for card in [rtl, short, long] {
            let id = try XCTUnwrap(card.identifier.split(separator: ".").last.map(String.init))
            let play = app.buttons["queue.play.\(id)"]
            let more = app.buttons["queue.more.\(id)"]
            assertStack(play: play, more: more, beside: card)
            XCTAssertEqual(play.frame.union(more.frame).midY, card.frame.midY, accuracy: 1)
        }
        let initialRTL = rtl.frame, initialLong = long.frame
        capture("09-Queue fixed rows, start of titles", in: app)
        XCTAssertTrue(rtl.waitForExistence(timeout: 1))
        awaitTitleMotion()
        XCTAssertEqual(rtl.frame, initialRTL, "Moving RTL glyphs must not alter the card layout")
        XCTAssertEqual(long.frame, initialLong, "Moving LTR glyphs must not alter the card layout")
        capture("10-Queue fixed rows, sliding titles", in: app)
    }

    @MainActor
    func testNamedAndCustomPaintQueueWithoutMovingItsControls() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "suite-theme-correctness", withExtension: "json"))
        let synthetic = try Data(contentsOf: url)
        let cases: [(selection: String, label: String, canvas: UInt32, surface: UInt32, current: UInt32, control: UInt32)] = [
            ("preset/nightshade", "Synthetic dark", 0x171C24, 0x232B35, 0x1D232D, 0xF5C068),
            ("preset/linen", "Synthetic light", 0xF4F0E9, 0xFAF9F5, 0xEBE4D9, 0x253969),
            ("queue-proof-custom", "Custom lilac", 0x171C24, 0x232B35, 0x1D232D, 0xD6BBFF)
        ]
        for proof in cases {
            let app = openQueue(fixture: "playback-queue-layout", themePreview: proof.selection, syntheticCatalog: synthetic)
            let rtl = row("מסע בעקבות האור הראשון", in: app)
            let short = row("Hi", in: app)
            let long = row("The very long Queue title", in: app)
            XCTAssertTrue(rtl.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(short.isHittable && long.isHittable)
            XCTAssertEqual(rtl.frame.height, short.frame.height, accuracy: 1)
            XCTAssertEqual(long.frame.height, short.frame.height, accuracy: 1)
            let id = try XCTUnwrap(rtl.identifier.split(separator: ".").last.map(String.init))
            let play = app.buttons["queue.play.\(id)"]
            let more = app.buttons["queue.more.\(id)"]
            assertStack(play: play, more: more, beside: rtl)
            play.tap()
            XCTAssertTrue(app.staticTexts["Now Playing"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(play.label, "Pause")
            assertStack(play: play, more: more, beside: rtl)
            let frame = app.screenshot()
            try assertPaint(proof.canvas, in: frame, minimum: 100)
            try assertPaint(proof.surface, in: frame, minimum: 125)
            try assertPaint(proof.current, in: frame, minimum: 100)
            try assertPaint(proof.control, in: frame, minimum: 9)
            let attachment = XCTAttachment(screenshot: frame)
            attachment.name = "Queue paint: \(proof.label)"
            attachment.lifetime = .keepAlways
            add(attachment)
            more.tap()
            XCTAssertTrue(app.buttons["Move to End"].waitForExistence(timeout: 5), app.debugDescription)
            app.terminate()
        }
    }

    @MainActor
    func testDesignLanguageKeepsNowPlayingControlsUsable() throws {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue-active", colorScheme: "light")
        let first = row(hebrewFirst, in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        let id = try XCTUnwrap(first.identifier.split(separator: ".").last.map(String.init))
        app.buttons["queue.play.\(id)"].tap()
        let open = app.buttons["now-playing.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        capture("Design language 01 Queue and clipped mini-player title", in: app)
        open.tap()
        let close = app.buttons["Close Now Playing"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let seek = app.sliders["Playback position"]
        XCTAssertTrue(seek.exists)
        let forward = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Skip forward ")).firstMatch
        XCTAssertTrue(forward.isHittable)
        XCTAssertTrue(app.frame.contains(forward.frame))
        capture("Design language 02 Now Playing artwork and controls", in: app)
        close.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 8))
    }

    @MainActor
    private func assertPaint(_ hex: UInt32, in screenshot: XCUIScreenshot, minimum: Int) throws {
        let source = try XCTUnwrap(UIImage(data: screenshot.pngRepresentation)?.cgImage)
        let side = 120
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: side, height: side,
              bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.interpolationQuality = .none
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let channels = [Int((hex >> 16) & 255), Int((hex >> 8) & 255), Int(hex & 255)]
        let hits = stride(from: 0, to: pixels.count, by: 4).filter { offset in
            channels.enumerated().allSatisfy { abs(Int(pixels[offset + $0.offset]) - $0.element) <= 2 }
        }
        XCTAssertGreaterThanOrEqual(hits.count, minimum, "Missing Queue paint #\(String(hex, radix: 16))")
    }

    @MainActor
    func testClearPlayedCanBeUndone() {
        continueAfterFailure = false
        let app = openQueue(fixture: "playback-queue")
        let first = row("The first light", in: app)
        let second = row("Under the canopy", in: app)
        let third = row("Across the ridgeline", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        let undo = app.buttons["Undo"]

        clearPlayed(in: app)
        XCTAssertFalse(undo.waitForExistence(timeout: 1), "Nothing was played, so there is nothing to undo")

        for episode in [first, third] {
            markPlayed(episode, in: app)
        }
        clearPlayed(in: app)
        XCTAssertTrue(app.staticTexts["Removed 2 episodes"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(third.exists)
        capture("Clear Played with Undo", in: app)
        undo.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(third.waitForExistence(timeout: 5), app.debugDescription)
        assertOrder(first, second, third)
        XCTAssertFalse(undo.exists)
        capture("Clear Played undone", in: app)
    }

    @MainActor
    func testUndoStaysWhenClearPlayedEmptiesTheQueue() {
        continueAfterFailure = false
        let app = openQueue(fixture: "theme-preview")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "episode.row."))
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 15), app.debugDescription)
        let before = (0..<3).map { rows.element(boundBy: $0).identifier }
        for identifier in before {
            markPlayed(app.buttons[identifier], in: app)
        }

        clearPlayed(in: app)
        XCTAssertTrue(app.staticTexts["Queue Is Empty"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Removed 3 episodes"].exists)
        capture("Clear Played emptied the Queue", in: app)
        app.buttons["Undo"].tap()

        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual((0..<3).map { rows.element(boundBy: $0).identifier }, before)
    }

    /// A freshly booted simulator can drop the first swipe, so it is made again if no button appears.
    @MainActor
    private func markPlayed(_ episode: XCUIElement, in app: XCUIApplication) {
        let button = app.buttons["Mark Played"]
        episode.swipeRight()
        if !button.waitForExistence(timeout: 5) { episode.swipeRight() }
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        button.tap()
    }

    @MainActor
    private func clearPlayed(in app: XCUIApplication) {
        app.buttons["shell.more"].tap()
        app.buttons["Clear Played"].tap()
    }

    @MainActor
    private func awaitTitleMotion() {
        // Let the real simulator animation advance past its initial reading pause without a touch.
        let elapsed = expectation(description: "Queue title advanced past the reading pause")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { elapsed.fulfill() }
        wait(for: [elapsed], timeout: 5)
    }

    @MainActor
    private func openQueue(fixture: String, colorScheme: String = "dark", themePreview: String? = nil,
                           syntheticCatalog: Data? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "playback-queue-ui-\(UUID())",
            "JIMMY_DEMO_FIXTURE": fixture,
            "JIMMY_DEMO_COLOR_SCHEME": colorScheme,
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"
        ]
        if let themePreview { app.launchEnvironment["JIMMY_DEMO_THEME_PREVIEW"] = themePreview }
        if let syntheticCatalog {
            app.launchEnvironment["JIMMY_DEMO_THEME_PERSISTENCE_ID"] = UUID().uuidString
            app.launchEnvironment["JIMMY_THEME_CORRECTNESS_FIXTURE"] = syntheticCatalog.base64EncodedString()
        }
        app.launch()

        return app
    }

    @MainActor
    private func elapsedTime(in app: XCUIApplication, nowPlayingStill: String? = nil) throws -> Int {
        app.buttons["now-playing.open"].tap()
        let slider = app.sliders["Playback position"]
        XCTAssertTrue(slider.waitForExistence(timeout: 8), app.debugDescription)
        if let nowPlayingStill { capture(nowPlayingStill, in: app) }
        let value = try XCTUnwrap(slider.value as? String)
        let units = try XCTUnwrap(value.components(separatedBy: " of ").first).split(separator: ":")
        let elapsed = try units.reduce(0) { try $0 * 60 + XCTUnwrap(Int($1)) }
        app.buttons["Close Now Playing"].tap()
        return elapsed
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
    private func assertStack(play: XCUIElement, more: XCUIElement, beside row: XCUIElement,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(play.isHittable && more.isHittable, file: file, line: line)
        let playFrame = play.frame
        let moreFrame = more.frame
        XCTAssertEqual(playFrame.midX, moreFrame.midX, accuracy: 1, file: file, line: line)
        XCTAssertGreaterThan(playFrame.midX, row.frame.midX, file: file, line: line)
        XCTAssertGreaterThanOrEqual(moreFrame.minY, playFrame.maxY - 1, file: file, line: line)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
