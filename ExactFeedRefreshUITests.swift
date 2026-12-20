import XCTest

final class ExactFeedRefreshUITests: XCTestCase {
    @MainActor
    func testLibraryPullToRefreshShowsTheNewEpisodeOnTheFollowedShow() throws {
        let app = launch(openFollowedShow: false)
        let show = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "PODCAST_TITLE")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 30), "Fixture subscription should be visible in the Library grid")
        show.tap()
        assertBefore(app, name: "01-library-before")

        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.exists)
        back.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        pull(app)
        show.tap()
        assertAfter(app, name: "02-library-after")
    }

    @MainActor
    func testShowPullToRefreshShowsTheNewEpisodeOnTheFollowedShow() throws {
        let app = launch(openFollowedShow: true)
        assertBefore(app, name: "03-show-before")
        pull(app)
        assertAfter(app, name: "04-show-after")
    }

    @MainActor
    private func launch(openFollowedShow: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-exactFeedRefreshProof", "-AppleLanguages", "(en)"]
        if openFollowedShow { app.launchArguments.append("-proofOpenFollowedShow") }
        app.launch()
        return app
    }

    @MainActor
    private func pull(_ app: XCUIApplication) {
        let screen = app.windows.firstMatch
        let start = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.32))
        let end = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.90))
        start.press(forDuration: 0.08, thenDragTo: end)
    }

    @MainActor
    private func rows(_ app: XCUIApplication) -> (before: XCUIElement, after: XCUIElement) {
        let before = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "BASELINE_TITLE_PREFIX")).firstMatch
        let after = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "TARGET_TITLE_PREFIX")).firstMatch
        return (before, after)
    }

    @MainActor
    private func assertBefore(_ app: XCUIApplication, name: String) {
        let episodes = rows(app)
        XCTAssertTrue(episodes.before.waitForExistence(timeout: 30), "Cached release should be visible on the followed show's page")
        XCTAssertFalse(episodes.after.exists, "New release should not be in the seeded snapshot")
        capture(name, app)
    }

    @MainActor
    private func assertAfter(_ app: XCUIApplication, name: String) {
        let episodes = rows(app)
        XCTAssertTrue(episodes.after.waitForExistence(timeout: 25), "Publisher's new release must become a visible episode row")
        XCTAssertTrue(episodes.before.exists, "The older episode should remain")
        XCTAssertLessThan(episodes.after.frame.minY, episodes.before.frame.minY, "Newest release should be above the previous release")
        capture(name, app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
