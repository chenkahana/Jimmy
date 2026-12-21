import XCTest
import Foundation

/// Copied into the UI test target on each pinned app worktree. App source stays untouched.
final class JimmyRTLTitleComparisonTests: XCTestCase {
    @MainActor
    func testSafeTitleViewport() throws {
        continueAfterFailure = false
        let requested = ProcessInfo.processInfo.environment["JIMMY_RTL_EVIDENCE_TOKEN"]
        let token = requested.flatMap(UUID.init(uuidString:)) ?? UUID()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("jimmy-rtl-live-\(token)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let epoch = ProcessInfo.processInfo.systemUptime
        var marks = [String]()
        func note(_ event: String) throws {
            let line = "\(ProcessInfo.processInfo.systemUptime - epoch) \(event)"
            marks.append(line)
            try Data((marks.joined(separator: "\n") + "\n").utf8)
                .write(to: output.appendingPathComponent("progress.txt"), options: .atomic)
            FileHandle.standardError.write(Data(("JIMMY_RTL_EVENT \(line)\n").utf8))
        }
        FileHandle.standardError.write(Data(("JIMMY_RTL_EVIDENCE_DIR \(output.path)\n").utf8))
        try note("Fixture ready; launching app")
        let app = XCUIApplication()
        let title = "מסע בעקבות האור הראשון | סיפורים מהדרך, פרק 108"
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "rtl-viewport-\(token)",
            "JIMMY_DEMO_FIXTURE": "playback-queue-layout",
            "JIMMY_DEMO_COLOR_SCHEME": "dark",
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://queue"
        ]
        app.launch()
        try note("App launch and automation returned")
        // Persist pixels before asserting or dismissing. This does not rely on XCResult finalization.
        func shot(_ name: String) throws {
            let image = app.screenshot()
            try image.pngRepresentation.write(to: output.appendingPathComponent("\(name).png"), options: .atomic)
            try note("Captured \(name)")
        }
        func check(_ passed: Bool, _ desc: String, file: StaticString = #filePath, line: UInt = #line) throws {
            try note("Assertion \(passed ? "pass" : "fail"): \(desc)")
            XCTAssertTrue(passed, desc, file: file, line: line)
        }
        func waitForFrame(_ seconds: Double) {
            let ready = expectation(description: "Observe marquee phase")
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { ready.fulfill() }
            wait(for: [ready], timeout: seconds + 3)
        }
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "episode.row.", title)).firstMatch
        try check(row.waitForExistence(timeout: 15), "Offline Hebrew episode exists")
        try check(row.label.contains(title), "Queue element exposes the full Hebrew title")
        let id = try XCTUnwrap(row.identifier.split(separator: ".").last.map(String.init))
        let play = app.buttons["queue.play.\(id)"]
        let rowFrame = row.frame
        let playFrame = play.frame
        try check(play.isHittable && app.frame.contains(playFrame) && rowFrame.minY < playFrame.midY && playFrame.midY < rowFrame.maxY,
                  "Queue transport stays within its visual row and screen")
        play.tap()
        let open = app.buttons["now-playing.open"]
        try check(open.waitForExistence(timeout: 10), "Mini-player opens")
        try shot("queue-00")
        waitForFrame(0.9)
        try shot("queue-01")
        open.tap()
        let close = app.buttons["Close Now Playing"]
        try check(close.waitForExistence(timeout: 12), "Expanded Now Playing opened")
        let seek = app.sliders["Playback position"]
        try check(seek.exists && app.frame.contains(seek.frame), "Playback control is visible and in bounds")
        try note("Geometry screen=\(app.frame) queue=\(rowFrame) close=\(close.frame) seek=\(seek.frame)")
        for i in 0...9 {
            try shot(String(format: "expanded-%02d", i))
            if i < 9 { waitForFrame(0.45) }
        }
        try note("All visual samples saved before teardown")
        close.tap()
        try check(open.waitForExistence(timeout: 8), "Closed back to Queue")
    }
}
