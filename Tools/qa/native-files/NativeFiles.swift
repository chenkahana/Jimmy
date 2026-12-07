import XCTest
import Foundation

@MainActor final class NativeFiles: XCTestCase {
    private lazy var app = XCUIApplication(bundleIdentifier: "com.chenkahana.Jimmy")
    private lazy var files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
    private lazy var spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func snapshot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
        for root in [app, files, spring] where root.state == .runningForeground {
            let a = XCTAttachment(string: root.debugDescription); a.name = name + "-AX"
            a.lifetime = .keepAlways; add(a)
        }
    }

    private func hit(_ label: String, prefix: Bool = false, within seconds: Double = 5) -> XCUIElement? {
        let predicate = prefix ? NSPredicate(format: "label BEGINSWITH[c] %@", label)
                               : NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", label, label)
        let limit = Date().addingTimeInterval(seconds)
        repeat {
            let roots = [app, files, spring].filter { $0.state == .runningForeground }
            for root in roots {
                for kind in [XCUIElement.ElementType.button, .cell, .staticText, .other] {
                    let matches = root.descendants(matching: kind).matching(predicate).allElementsBoundByIndex
                    if let element = matches.first(where: { $0.exists && $0.isHittable }) { return element }
                }
            }
            usleep(250_000)
        } while Date() < limit
        return nil
    }

    private func tap(_ label: String, prefix: Bool = false, seconds: Double = 6) throws {
        guard let element = hit(label, prefix: prefix, within: seconds) else {
            snapshot("Missing-" + label)
            throw NSError(domain: "NativeFiles missing: " + label, code: 1)
        }
        element.tap()
    }

    // The system picker is embedded within Jimmy. A visible Browse button can
    // be in the AX tree without reporting isHittable through that host.
    private func browsePicker() -> Bool {
        for root in [app, files, spring] where root.state == .runningForeground {
            let picker = root.descendants(matching: .other)
                .matching(identifier: "Browse View (Picker)").firstMatch
            guard picker.exists else { continue }
            let browse = picker.buttons.matching(NSPredicate(format: "label ==[c] %@", "Browse")).firstMatch
            guard browse.exists else { continue }
            let frame = browse.frame
            let bounds = root.frame
            guard !frame.isEmpty, !bounds.isEmpty,
                  bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            print("QA_NATIVE_BROWSE_TAP frame=\(frame) hittable=\(browse.isHittable) selected=\(browse.isSelected)")
            // Tap the center of the inspected system control, not a hardcoded
            // coordinate; this also handles the embedded-picker AX hit-test gap.
            root.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: frame.midX - bounds.minX, dy: frame.midY - bounds.minY)).tap()
            return true
        }
        return false
    }

    private func checkImport(_ filePrefix: String, expected: String) throws {
        continueAfterFailure = false
        app.launch()
        XCTAssertNil(hit(expected, prefix: true, within: 1), "Fixture title must not be pre-seeded in Jimmy")
        try tap("Choose an Export File", seconds: 35)
        usleep(500_000)
        snapshot("Picker-Initial")

        let helper = "QA Import Fixtures"
        if hit(filePrefix, prefix: true, within: 1) == nil && hit(helper, within: 1) == nil {
            for _ in 0..<3 {
                if hit("On My iPhone", within: 1) != nil { break }
                if browsePicker() {
                    if hit("On My iPhone", within: 5) != nil || hit(helper, within: 1) != nil { break }
                    if hit(filePrefix, prefix: true, within: 1) != nil { break }
                }
                else if let back = hit("Back", within: 2) { back.tap() }
                else { break }
            }
            if hit(helper, within: 1) == nil && hit(filePrefix, prefix: true, within: 1) == nil {
                snapshot("Picker-After-Browse")
                try tap("On My iPhone", seconds: 12)
            }
        }
        if hit(filePrefix, prefix: true, within: 1) == nil { try tap(helper, seconds: 12) }
        guard let document = hit(filePrefix, prefix: true, within: 15) else {
            snapshot("Picker-Fixture-Not-Visible")
            XCTFail("NATIVE_PROVIDER_FIXTURE_NOT_VISIBLE: " + filePrefix); return
        }
        print("QA_NATIVE_FIXTURE_VISIBLE " + document.label)
        snapshot("Picker-Fixture-Visible")
        document.tap()
        if let open = hit("Open", within: 5) { open.tap() }
        if filePrefix == "qa-apple-style-48" {
            let summary = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@", "Added 2 shows")).firstMatch
            guard summary.waitForExistence(timeout: 65) else {
                snapshot("Apple-Style-OPML-Summary-Missing")
                XCTFail("No native OPML completion summary for two nested subscriptions")
                return
            }
            snapshot("Apple-Style-OPML-Summary")
            XCTAssertTrue(app.debugDescription.contains(expected), "Orchard result must be present")
            XCTAssertTrue(app.debugDescription.contains("QA Apple-Style Cedar"), "Nested Cedar result must be present")
            print("QA_APPLE_STYLE_OPML_SUMMARY_VERIFIED")
            return
        }
        if filePrefix == "qa-podcast-history" {
            // This layout shows a result summary but not an Open Library button.
            let summary = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@", "Added 1 show")).firstMatch
            guard summary.waitForExistence(timeout: 65) else {
                snapshot("Podcast-History-Summary-Missing")
                XCTFail("No native Podcast Export import summary")
                return
            }
            let ax = app.debugDescription
            snapshot("Podcast-History-Import-Summary")
            XCTAssertTrue(ax.contains("1 episode marked played."))
            XCTAssertTrue(ax.contains("1 episode to pick up, now in your Queue."))
            XCTAssertTrue(ax.contains(expected), "The real imported show must appear in the result.")
            print("QA_NATIVE_HISTORY_SUMMARY_VERIFIED")
            // Keep the app state intact. The driver terminates it and verifies the on-disk DB.
            return
        }
        guard let done = hit("Open Library", within: 65) else {
            snapshot("Import-No-Library-Button"); XCTFail("No completion view after picking " + filePrefix); return
        }
        snapshot("Import-Result")
        let added = hit("Added 1 show", within: 5)
        XCTAssertNotNil(added, "Document was selected but did not import exactly one subscription")
        done.tap()
        guard hit(expected, prefix: true, within: 30) != nil else {
            snapshot("Library-Show-Missing"); XCTFail("Imported show missing from Library: " + expected); return
        }
        print("QA_NATIVE_IMPORT_VERIFIED " + filePrefix + " -> " + expected)
        snapshot("Library-Imported-Show")
    }

    func testAppleStyleOPML() throws { try checkImport("qa-apple-style-48", expected: "QA Apple-Style Orchard & News") }
    func testAppleStyleOPMLExport() throws {
        try checkImport("qa-apple-style-48", expected: "QA Apple-Style Orchard & News")
        app.terminate()
        app.launchArguments = ["-skipOnboarding", "-selectedTab", "library", "-autoRestoreLastEpisode", "NO"]
        app.launch()
        XCTAssertNotNil(hit("QA Apple-Style Cedar", prefix: true, within: 25), "Fixture must be in Library before export")
        try tap("More", seconds: 15)
        try tap("Settings", seconds: 8)
        var export: XCUIElement?
        for _ in 0..<7 {
            if let element = hit("Export App Data", within: 2) { export = element; break }
            app.swipeUp()
        }
        guard let export else { snapshot("Native-Export-Control-Missing"); XCTFail("Export App Data is not hittable"); return }
        snapshot("Native-Export-Before-Tap")
        export.tap()
        print("QA_NATIVE_EXPORT_APP_DATA_TAPPED")
        usleep(1_500_000)
        snapshot("Native-Export-After-Tap")
    }
    func testOPML() throws { try checkImport("qa-opml-47", expected: "QA OPML Orchard") }
    func testSpotify() throws { try checkImport("YourLibrary", expected: "The Daily") }
    func testGoogle() throws { try checkImport("qa-takeout-50", expected: "QA Takeout Orchard") }
    func testPodcastHistory() throws { try checkImport("qa-podcast-history", expected: "QA Apple History Orchard") }
}
