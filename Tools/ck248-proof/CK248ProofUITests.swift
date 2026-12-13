import Foundation
import XCTest

final class CK248ProofUITests: XCTestCase {
    @MainActor
    func testCopiedV26PreviewAddRelaunchAndNativeQueuePlay() throws {
        let app = XCUIApplication()
        let caseID = UUID().uuidString
        let port = "@CK248_PORT@"
        app.launchEnvironment = ["CK248_CASE_ID": caseID, "CK248_LOOPBACK_PORT": port,
                                 "JIMMY_SCREENSHOT_ROUTE": "queue"]
        record("CK248 CASE \(caseID)")
        app.launch()
        openQueue(app)
        expect(app, ["queue=CK248 A1,CK248 A2", "followed=1", "player=none", "c=none"])
        play("CK248 A1", app)
        expect(app, ["player=CK248 A1", "playing=true"], advancing: true)

        app.buttons["ck248.open-preview"].tap()
        XCTAssertTrue(app.buttons["Follow"].waitForExistence(timeout: 12))
        addFromPreview(app)
        addFromPreview(app)
        XCTAssertTrue(app.buttons["Follow"].exists, "Add must not Follow")
        app.buttons["ck248.close-preview"].tap()
        let added = expect(app, ["queue=CK248 A1,CK248 A2,CK248 C1", "followed=1",
                                  "player=CK248 A1", "playing=true"], advancing: true)
        let id = try XCTUnwrap(added.components(separatedBy: ";c=").last)
        XCTAssertNotNil(UUID(uuidString: id))
        record("CK248 APPENDED \(id)")

        // Force a new app process against the same copy, without re-seeding the v26 fixture.
        app.terminate()
        app.launchEnvironment["CK248_CASE_ID"] = caseID
        app.launch()
        openQueue(app)
        expect(app, ["queue=CK248 A1,CK248 A2,CK248 C1", "followed=1", "player=none", "c=\(id)"])
        record("CK248 RELAUNCHED \(id)")
        play("CK248 C1", app)
        expect(app, ["queue=CK248 C1,CK248 A1,CK248 A2", "followed=1",
                     "player=CK248 C1", "playing=true", "c=\(id)"], advancing: true)
        record("CK248 NATIVE_PLAY_ADVANCED \(id)")

        // Repeatable Remove/Undo with C no longer the active episode.
        play("CK248 A1", app)
        expect(app, ["queue=CK248 A1,CK248 C1,CK248 A2", "player=CK248 A1", "playing=true"], advancing: true)
        row("CK248 C1", app).swipeLeft()
        let remove = app.buttons["Remove from Queue"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        let orderAfterRemove = NSPredicate(format: "label CONTAINS %@", "queue=CK248 A1,CK248 A2;")
        let removed = XCTNSPredicateExpectation(predicate: orderAfterRemove, object: app.staticTexts["ck248.checkpoint"])
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 2), .completed)
        XCTAssertTrue(undo.isHittable, "The existing transient Undo must still be visible")
        undo.tap()
        expect(app, ["queue=CK248 A1,CK248 C1,CK248 A2", "c=\(id)"])
        record("CK248 REMOVE_UNDO \(id)")

        app.buttons["ck248.open-preview"].tap()
        let follow = app.buttons["Follow"].firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 12))
        record("CK248 EXPLICIT_FOLLOW_TAP")
        follow.tap()
        XCTAssertTrue(app.buttons["Following"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["ck248.close-preview"].tap()
        expect(app, ["queue=CK248 A1,CK248 C1,CK248 A2", "followed=2", "c=\(id)"])
        record("CK248 FOLLOWED_SAME_ID \(id)")
        app.terminate()
    }

    @MainActor
    private func openQueue(_ app: XCUIApplication) {
        let tab = app.tabBars.buttons["Queue"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 16))
        tab.tap()
        XCTAssertTrue(row("CK248 A1", app).waitForExistence(timeout: 12))
    }

    @MainActor
    private func row(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    @MainActor
    private func play(_ name: String, _ app: XCUIApplication) {
        let element = row(name, app)
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        // Queue deliberately exposes a single VoiceOver row; touch lands on the visible Play
        // glyph at trailing. Use its row's real frame, never a hidden test action to start audio.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: window.frame.width - 39,
                     dy: element.frame.maxY - window.frame.minY - 24)
        ).tap()
    }

    @MainActor
    private func addFromPreview(_ app: XCUIApplication) {
        let item = row("CK248 C1", app)
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        if !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.isHittable, "The existing EpisodeRow button must be visible")
        item.press(forDuration: 1)
        let add = app.buttons["Add to Queue"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
    }

    @MainActor
    private func record(_ message: String) {
        print(message)
        let attachment = XCTAttachment(string: message)
        attachment.name = "CK248-checkpoint"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor @discardableResult
    private func expect(_ app: XCUIApplication, _ fields: [String], advancing: Bool = false) -> String {
        let item = app.staticTexts["ck248.checkpoint"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        let deadline = Date().addingTimeInterval(14)
        repeat {
            let label = item.label
            let value = label.components(separatedBy: ";position=").last?.components(separatedBy: ";").first ?? ""
            if fields.allSatisfy(label.contains) && (!advancing || (Int(value) ?? 0) >= 1) {
                record("CK248 CHECK \(label)")
                return label
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        } while Date() < deadline
        XCTFail("Expected \(fields), advancing=\(advancing), got \(item.label)")
        return item.label
    }
}
