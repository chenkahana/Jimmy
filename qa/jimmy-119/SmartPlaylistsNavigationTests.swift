import XCTest

final class SmartPlaylistsNavigationTests: XCTestCase {
    @MainActor
    func testLibraryMenuOpensAllRulesAndShowsLiveResults() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)"]
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "smart-playlists-\(UUID())",
            "JIMMY_DEMO_FIXTURE": "playback-queue-active",
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://library"
        ]
        app.launch()
        let library = app.navigationBars["Library"]
        if !library.waitForExistence(timeout: 9) {
            let tab = app.tabBars.buttons["Library"]
            XCTAssertTrue(tab.waitForExistence(timeout: 5), app.debugDescription)
            tab.tap()
        }
        XCTAssertTrue(library.waitForExistence(timeout: 10), app.debugDescription)
        let more = library.buttons["shell.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        let route = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.smart-playlists", "Smart Playlists")).firstMatch
        XCTAssertTrue(route.waitForExistence(timeout: 5), app.debugDescription)
        capture("01 Library menu", app)
        route.tap()
        let index = app.navigationBars["Smart Playlists"]
        XCTAssertTrue(index.waitForExistence(timeout: 7), app.debugDescription)
        for label in ["Recently Added", "In Progress", "Downloaded", "Unplayed", "Starred"] {
            XCTAssertTrue(app.staticTexts[label].exists || app.buttons[label].exists, app.debugDescription)
        }
        capture("02 Smart Playlists", app)
        let progress = app.descendants(matching: .any)["smart-playlist.inProgress"].firstMatch
        if progress.exists && progress.isHittable { progress.tap() }
        else { app.staticTexts["In Progress"].tap() }
        let detail = app.navigationBars["In Progress"]
        XCTAssertTrue(detail.waitForExistence(timeout: 7), app.debugDescription)
        let seededEpisode = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "מסע בעקבות האור הראשון")).firstMatch
        XCTAssertTrue(seededEpisode.waitForExistence(timeout: 15), app.debugDescription)
        capture("03 In Progress rule detail", app)
        detail.buttons.firstMatch.tap()
        XCTAssertTrue(index.waitForExistence(timeout: 5), app.debugDescription)
        let starred = app.descendants(matching: .any)["smart-playlist.starred"].firstMatch
        if starred.exists && starred.isHittable { starred.tap() }
        else { app.staticTexts["Starred"].tap() }
        XCTAssertTrue(app.navigationBars["Starred"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No episodes"].waitForExistence(timeout: 8), app.debugDescription)
        capture("04 Starred rule empty detail", app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let still = XCTAttachment(screenshot: app.screenshot())
        still.name = name
        still.lifetime = .keepAlways
        add(still)
    }
}
