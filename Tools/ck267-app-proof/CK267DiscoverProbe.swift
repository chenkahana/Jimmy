import XCTest

@MainActor
final class CK267DiscoverProbe: XCTestCase {
    func testSwipePagingVerticalScrollAndSystemReduceMotion() throws {
        continueAfterFailure = false
        print("CK267_CHECKPOINT_BEGIN")
        try setSystemReduceMotion(false)
        print("CK267_CHECKPOINT_STANDARD_SETTINGS")
        var app = try openDiscover()
        print("CK267_CHECKPOINT_DISCOVER_OPEN")
        let first = app.staticTexts["Fixture: Voices beneath the surface"]
        let second = app.staticTexts["Fixture: The night sky"]
        XCTAssertTrue(first.waitForExistence(timeout: 8), "CK267_ASSERT_INITIAL_TITLE")
        XCTAssertTrue(app.buttons["Feature 1 of 3"].isSelected, "CK267_ASSERT_INITIAL_PAGE_SELECTION")
        first.swipeLeft()
        XCTAssertTrue(second.waitForExistence(timeout: 5), "CK267_ASSERT_SWIPE_TITLE")
        XCTAssertTrue(app.buttons["Feature 2 of 3"].isSelected, "CK267_ASSERT_SWIPE_PAGE_SELECTION")
        XCTAssertTrue(app.staticTexts["reduced=false;animated=true"].waitForExistence(timeout: 5), "CK267_ASSERT_STANDARD_MOTION_RECEIPT")
        XCTAssertTrue(app.links["Episode source"].exists || app.buttons["Episode source"].exists, "CK267_ASSERT_SOURCE_ACCESSIBLE")
        XCTAssertTrue(app.links["Synthetic license"].exists || app.buttons["Synthetic license"].exists, "CK267_ASSERT_LICENSE_ACCESSIBLE")

        // Drag vertically from the same actual hero row; then return to verify paging did not change.
        print("CK267_CHECKPOINT_FIRST_SWIPE")
        let topics = app.staticTexts["Browse Topics"]
        let heroBeforeScroll = second.frame.minY
        second.swipeUp()
        XCTAssertTrue(topics.waitForExistence(timeout: 5), "CK267_ASSERT_TOPICS_PRESENT")
        XCTAssertTrue(topics.isHittable, "CK267_ASSERT_TOPICS_HITTABLE")
        XCTAssertTrue(!second.isHittable || second.frame.minY < heroBeforeScroll - 40,
                      "CK267_ASSERT_VERTICAL_SCROLL: Vertical gesture on the hero must move the real Discover scroll view")
        app.swipeDown()
        if !second.isHittable { app.swipeDown() }
        XCTAssertTrue(second.isHittable, "CK267_ASSERT_RETURN_TITLE_HITTABLE")
        XCTAssertTrue(app.buttons["Feature 2 of 3"].isSelected, "CK267_ASSERT_SCROLL_PRESERVES_PAGE")
        app.buttons["Feature 3 of 3"].tap()
        XCTAssertTrue(app.staticTexts["Fixture: Life at low tide"].waitForExistence(timeout: 5), "CK267_ASSERT_PAGE_BUTTON_TITLE")
        XCTAssertTrue(app.buttons["Feature 3 of 3"].isSelected, "CK267_ASSERT_PAGE_BUTTON_SELECTION")
        print("CK267_NATIVE_SWIPE_SCROLL_PAGE_CONTROL_AX_PASS")

        app.terminate()
        try setSystemReduceMotion(true)
        print("CK267_CHECKPOINT_REDUCED_SETTINGS")
        app = try openDiscover()
        let firstReduced = app.staticTexts["Fixture: Voices beneath the surface"]
        XCTAssertTrue(firstReduced.waitForExistence(timeout: 5), "CK267_ASSERT_REDUCED_INITIAL_TITLE")
        firstReduced.swipeLeft()
        XCTAssertTrue(app.staticTexts["Fixture: The night sky"].waitForExistence(timeout: 5), "CK267_ASSERT_REDUCED_SWIPE_TITLE")
        XCTAssertTrue(app.staticTexts["reduced=true;animated=false"].waitForExistence(timeout: 5), "CK267_ASSERT_REDUCED_MOTION_RECEIPT")
        XCTAssertTrue(app.buttons["Feature 2 of 3"].isSelected, "CK267_ASSERT_REDUCED_PAGE_SELECTION")
        print("CK267_ACTUAL_REDUCE_MOTION_PAGING_PASS")
    }

    private func openDiscover() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ck267FixtureProof", "-skipOnboarding", "-selectedTab", "queue", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let tab = app.tabBars.buttons["Search"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), "CK267_ASSERT_SEARCH_TAB_PRESENT")
        tab.tap()
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 10), "CK267_ASSERT_DISCOVER_NAV_PRESENT")
        return app
    }

    private func setSystemReduceMotion(_ enabled: Bool) throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        // Open actual Accessibility settings rather than editing simulator preferences or the app environment.
        let accessibility = settings.cells.containing(.staticText, identifier: "Accessibility").firstMatch
        for _ in 0..<5 where !accessibility.isHittable { settings.swipeUp() }
        XCTAssertTrue(accessibility.waitForExistence(timeout: 8), "CK267_ASSERT_SETTINGS_ACCESSIBILITY_PRESENT")
        XCTAssertTrue(accessibility.isHittable, "CK267_ASSERT_SETTINGS_ACCESSIBILITY_HITTABLE")
        accessibility.tap()
        let motion = settings.cells.containing(.staticText, identifier: "Motion").firstMatch
        XCTAssertTrue(motion.waitForExistence(timeout: 8), "CK267_ASSERT_SETTINGS_MOTION_PRESENT")
        motion.tap()
        let toggle = settings.switches["Reduce Motion"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), "CK267_ASSERT_SETTINGS_REDUCE_TOGGLE_PRESENT")
        let desired = enabled ? "1" : "0"
        if toggle.value as? String != desired { toggle.tap() }
        XCTAssertTrue(NSPredicate(format: "value == %@", desired).evaluate(with: toggle), "CK267_ASSERT_SETTINGS_REDUCE_TOGGLE_VALUE")
        settings.terminate()
    }
}
