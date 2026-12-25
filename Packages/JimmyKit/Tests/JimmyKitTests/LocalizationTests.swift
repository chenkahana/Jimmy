import Foundation
import Testing
@testable import JimmyKit

/// `String(localized:)` looks in the app's catalog unless it's told otherwise; JimmyKit's texts are in its own.
struct LocalizationTests {
    @Test func textsResolveInHebrewFromThePackage() throws {
        let path = try #require(Bundle.module.path(forResource: "he", ofType: "lproj"))
        let hebrew = try #require(Bundle(path: path))
        for (key, value) in [
            "Updated just now": "עודכן עכשיו",
            "This address isn't a podcast feed.": "הכתובת הזו היא לא פיד של פודקאסט.",
            "Show RSS Feed": "פיד ה-RSS של התוכנית"
        ] {
            #expect(hebrew.localizedString(forKey: key, value: nil, table: nil) == value)
        }
    }
}
