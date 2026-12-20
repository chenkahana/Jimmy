import XCTest
import Foundation

/// Both worktrees run this exact code against their unmodified app sources and the same offline episode.
final class JimmyRTLTitleComparisonTests: XCTestCase {
    @MainActor
    func testSafeTitleViewport() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "rtl-viewport-\(UUID())",
            "JIMMY_DEMO_FIXTURE": "playback-queue-active",
            "JIMMY_DEMO_COLOR_SCHEME": "dark",
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"
        ]
        app.launch()
        defer { app.terminate() }
        let title = "מסע בעקבות האור הראשון | סיפורים מהדרך"
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "episode.row.", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(row.label.contains(title))
        let id = try XCTUnwrap(row.identifier.split(separator: ".").last.map(String.init))
        app.buttons["queue.play.\(id)"].tap()
        let open = app.buttons["now-playing.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("jimmy-rtl-comparison", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try capture(app, "01-queue", into: output)
        open.tap()
        let close = app.buttons["Close Now Playing"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let seek = app.sliders["Playback position"]
        XCTAssertTrue(seek.exists)
        XCTAssertTrue(app.frame.contains(seek.frame))
        try capture(app, "02-expanded-opening", into: output)
        let afterFirstPan = expectation(description: "Observe the same fixed title viewport after its first scroll")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.3) { afterFirstPan.fulfill() }
        wait(for: [afterFirstPan], timeout: 5)
        try capture(app, "03-expanded-after-pan", into: output)
        close.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 8))
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String, into folder: URL) throws {
        let shot = app.screenshot()
        try shot.pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
