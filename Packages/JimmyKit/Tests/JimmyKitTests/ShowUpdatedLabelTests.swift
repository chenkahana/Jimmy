import XCTest
@testable import JimmyKit

final class ShowUpdatedLabelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let en = Locale(identifier: "en_US")
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func label(_ secondsAgo: TimeInterval?) -> String? {
        ShowUpdatedLabel.text(for: secondsAgo.map { now.addingTimeInterval(-$0) }, now: now, locale: en, calendar: cal)
    }

    func testUnknownDateShowsNothing() { XCTAssertNil(label(nil)) }
    func testUnderAnHourIsJustNow() { XCTAssertEqual(label(600), "Updated just now") }
    func testFutureDateIsJustNow() { XCTAssertEqual(label(-500), "Updated just now") }
    func testHoursAreRelative() {
        let text = label(5 * 3600)
        XCTAssertTrue(text?.hasPrefix("Updated ") == true)
        XCTAssertTrue(text?.contains("5") == true)
    }
    func testDaysAreRelative() { XCTAssertTrue(label(3 * 86_400)?.contains("3") == true) }
    func testOlderThanAWeekIsADate() {
        let text = label(20 * 86_400)
        XCTAssertTrue(text?.hasPrefix("Updated ") == true)
        XCTAssertFalse(text?.contains("ago") == true)
    }
    func testBadgeText() {
        XCTAssertNil(ShowUpdatedLabel.badgeText(count: 0))
        XCTAssertEqual(ShowUpdatedLabel.badgeText(count: 3), "3")
        XCTAssertEqual(ShowUpdatedLabel.badgeText(count: 9), "9")
        XCTAssertEqual(ShowUpdatedLabel.badgeText(count: 10), "9+")
    }
}
