import Foundation
import XCTest

final class PrivateHPRNativeProof: XCTestCase {
    private let title = "Is Piper TTS still open source in 2026?"
    private let topic = "TTS and open-source licensing"

    private func start(reset: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-skipOnboarding", "-discoverProductionProof", "-hprNativeProof", "-selectedTab", "queue", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("-hprNativeReset") }
        app.launchEnvironment["DISCOVER_PROOF_MODE"] = "normal"
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 10))
        return app
    }

    func testExplicitOptInAndRealPlaybackWithoutStoreChanges() throws {
        var app = start(reset: true)
        let flag = app.staticTexts["hpr-native.flag"]
        XCTAssertTrue(flag.waitForExistence(timeout: 15))
        XCTAssertEqual(flag.label, "flag=true;autoRestore=true")
        let baseline = try XCTUnwrap(storeState(app))
        XCTAssertEqual(baseline.split(separator: ";").first?.split(separator: ",").count, 2)
        XCTAssertTrue(baseline.contains(";follow="))
        XCTAssertFalse(baseline.contains(";follow=;"))
        XCTAssertTrue(baseline.hasSuffix(";storedPreview=false"))
        XCTAssertFalse(app.staticTexts[title].exists)
        capture("01-private-off-by-default", app)

        var toggle = app.switches[topic]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        try changeSwitch(toggle, from: "0", to: "1", in: app)
        guard app.staticTexts[title].waitForExistence(timeout: 20) else {
            capture("enabled-but-item-missing", app)
            XCTFail("Switch is verified on but the real item did not render")
            throw ProofError.cardMissing
        }
        for label in ["Hosted by Archer72", "Hacker Public Radio", "Episode source", "CC BY-SA 4.0"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: label).firstMatch.exists, "Missing visible credit: \(label)")
        }
        capture("02-opt-in-and-linked-credit", app)
        let play = app.buttons["Play \(title)"]
        for _ in 0..<4 where !play.isHittable { app.swipeUp() }
        XCTAssertTrue(play.isHittable)
        play.tap()
        wait(app, "real playback advances beyond three seconds", timeout: 60) { status in
            status.standalone && status.running && status.position >= 3
        }
        XCTAssertEqual(storeState(app), baseline)
        capture("03-real-playback", app)

        XCUIDevice.shared.press(.home)
        app.terminate()
        app = start(reset: false)
        wait(app, "same private episode restores paused", timeout: 30) { status in
            status.standalone && !status.running
        }
        XCTAssertEqual(storeState(app), baseline)
        capture("04-relaunch-paused-queue-unchanged", app)
        toggle = app.switches[topic]
        XCTAssertEqual(toggle.value as? String, "1")
        try changeSwitch(toggle, from: "1", to: "0", in: app)
        wait(app, "private playback clears on opt-out", timeout: 10) { !$0.standalone && !$0.running }
        XCTAssertFalse(app.staticTexts[title].exists)
        XCTAssertEqual(storeState(app), baseline)
        capture("05-opt-out", app)
    }

    func testSeedInstalledPilotForUpgrade() throws {
        let app = start(reset: true)
        let baseline = try XCTUnwrap(storeState(app))
        XCTAssertEqual(baseline.split(separator: ";").first?.split(separator: ",").count, 2)
        XCTAssertTrue(baseline.hasSuffix(";storedPreview=false"))
        XCTAssertFalse(app.staticTexts[title].exists)
        try changeSwitch(app.switches[topic], from: "0", to: "1", in: app)
        let play = app.buttons["Play \(title)"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        for _ in 0..<4 where !play.isHittable { app.swipeUp() }
        XCTAssertTrue(play.isHittable)
        play.tap()
        wait(app, "source build playback advances", timeout: 60) { $0.standalone && $0.running && $0.position >= 3 }
        XCTAssertEqual(storeState(app), baseline)
        attachStoreReceipt(baseline, leg: "BEFORE")
        XCUIDevice.shared.press(.home)
        app.terminate()
    }

    func testInPlaceUpgradePreservesPilotAndStore() throws {
        let app = start(reset: false)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 20))
        XCTAssertEqual(app.switches[topic].value as? String, "1")
        for label in ["Hosted by Archer72", "Hacker Public Radio", "Episode source", "CC BY-SA 4.0"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: label).firstMatch.exists)
        }
        wait(app, "upgraded pilot restored paused with its saved position", timeout: 30) {
            $0.standalone && !$0.running && $0.position >= 2
        }
        let after = try XCTUnwrap(storeState(app))
        XCTAssertTrue(after.hasSuffix(";storedPreview=false"))
        attachStoreReceipt(after, leg: "AFTER")
        app.terminate()
    }

    func testOrdinaryBuildDoesNotExposePreviewWithPriorOptIn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-skipOnboarding", "-discoverProductionProof", "-hprNativeProof", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["DISCOVER_PROOF_MODE"] = "normal"
        app.launch()
        let flag = app.staticTexts["hpr-native.flag"]
        XCTAssertTrue(flag.waitForExistence(timeout: 20))
        XCTAssertTrue(flag.label.hasPrefix("flag=false;"))
        XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches[topic].exists)
        XCTAssertFalse(app.staticTexts[title].exists)
        wait(app, "ordinary build must not restore the private player", timeout: 10) { !$0.standalone && !$0.running }
        let off = try XCTUnwrap(storeState(app))
        attachStoreReceipt(off, leg: "OFF")
    }

    private func attachStoreReceipt(_ value: String, leg: String) {
        let attachment = XCTAttachment(data: Data(value.utf8), uniformTypeIdentifier: "public.utf8-plain-text")
        attachment.name = "jimmy-combined-store-\(leg)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func changeSwitch(_ toggle: XCUIElement, from: String, to: String, in app: XCUIApplication) throws {
        guard toggle.waitForExistence(timeout: 10), toggle.isHittable, toggle.value as? String == from else {
            XCTFail("Topic switch not visibly hittable with expected value \(from)")
            throw ProofError.switchTransition
        }
        // On iOS the accessible switch can span the label and control. Tap the trailing knob, not the row center.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let predicate = NSPredicate(format: "value == %@", to)
        guard XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: toggle)], timeout: 5) == .completed else {
            capture("switch-transition-failed-before-card-check", app)
            XCTFail("Topic switch did not change \(from) → \(to); observed \(String(describing: toggle.value))")
            throw ProofError.switchTransition
        }
        capture("switch-value-\(to)-verified", app)
    }

    private enum ProofError: Error { case switchTransition, cardMissing }

    private func storeState(_ app: XCUIApplication) -> String? {
        let query = app.staticTexts["hpr-native.store"]
        let predicate = NSPredicate(format: "exists == true AND label BEGINSWITH %@", "queue=")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: query)
        return XCTWaiter.wait(for: [expectation], timeout: 15) == .completed ? query.label : nil
    }

    private func wait(_ app: XCUIApplication, _ reason: String, timeout: TimeInterval,
                      condition: @escaping ((standalone: Bool, running: Bool, position: Double)) -> Bool) {
        let status = app.staticTexts["hpr-native.playback"]
        let predicate = NSPredicate { _, _ in
            guard status.exists else { return false }
            let values = status.label.split(separator: ";").map(String.init)
            guard values.count == 3, let position = Double(values[2]) else { return false }
            return condition((values[0] == "true", values[1] == "true", position))
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout)
        XCTAssertEqual(result, .completed, "Expected \(reason); observed \(status.exists ? status.label : "no receipt")")
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
