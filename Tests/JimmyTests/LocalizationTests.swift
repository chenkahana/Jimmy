import JimmyKit
import XCTest
@testable import Jimmy

@MainActor
final class LocalizationTests: XCTestCase {
    private static let catalogs = [
        "Jimmy/Localizable", "Jimmy/Topics", "Jimmy/ThemeNotes", "Jimmy/InfoPlist", "Jimmy/AppShortcuts",
        "JimmyWidgets/Localizable", "JimmyWatch/Localizable", "Packages/JimmyKit/Sources/JimmyKit/Localizable"
    ]

    func testEveryTextHasAFinishedHebrewTranslation() throws {
        for name in Self.catalogs {
            for (key, entry) in try catalog(name) where entry["shouldTranslate"] as? Bool != false {
                let localizations = entry["localizations"] as? [String: Any] ?? [:]
                let units = Self.units(in: localizations["he"])
                XCTAssertFalse(units.isEmpty, "\(name): “\(key)” has no Hebrew")
                for unit in units {
                    XCTAssertEqual(unit.state, "translated", "\(name): “\(key)”")
                    XCTAssertFalse(unit.values.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }, "\(name): “\(key)” is empty")
                }
            }
        }
    }

    func testHebrewTakesTheSameValuesAsEnglish() throws {
        for name in Self.catalogs {
            for (key, entry) in try catalog(name) {
                let localizations = entry["localizations"] as? [String: Any] ?? [:]
                guard let hebrew = localizations["he"] as? [String: Any] else { continue }
                let english = localizations["en"] as? [String: Any] ?? [:]
                let expected = Self.specifiers(english, key: key)
                let isCount = Self.isPlural(hebrew)
                for unit in Self.units(in: hebrew["stringUnit"].map { ["stringUnit": $0] } ?? hebrew) {
                    for value in unit.values {
                        let found = Self.specifiers(in: value)
                        // "One episode" may leave the number out; it may not ask for a value that isn't there.
                        XCTAssertTrue(found == expected || (isCount && found.isSubset(of: expected)), "\(name): “\(key)” → “\(value)”")
                    }
                }
            }
        }
    }

    func testEveryCountHasTheHebrewPluralForms() throws {
        for name in Self.catalogs {
            for (key, entry) in try catalog(name) {
                let localizations = entry["localizations"] as? [String: Any] ?? [:]
                for forms in Self.pluralForms(in: localizations["he"]) {
                    XCTAssertEqual(forms, ["one", "two", "other"], "\(name): “\(key)”")
                }
                XCTAssertEqual(
                    Self.pluralForms(in: localizations["en"]).count, Self.pluralForms(in: localizations["he"]).count,
                    "\(name): “\(key)” counts in one language only"
                )
            }
        }
    }

    func testScreenTextsResolveInHebrew() throws {
        let hebrew = try hebrewBundle()
        let expected = [
            "Queue": "תור", "Library": "ספרייה", "Discover": "גילוי", "Settings": "הגדרות", "Up Next": "הבאים בתור",
            "Queue Is Empty": "התור ריק", "Sleep Timer": "טיימר שינה", "Chapters": "מקטעים", "Welcome to Jimmy": "ברוכים הבאים אל Jimmy"
        ]
        for (key, value) in expected {
            XCTAssertEqual(hebrew.localizedString(forKey: key, value: nil, table: nil), value)
        }
        XCTAssertEqual(hebrew.localizedString(forKey: "True Crime", value: nil, table: "Topics"), "פשע אמיתי")
        XCTAssertEqual(DiscoverTopic.title("A Topic Apple Adds Later"), "A Topic Apple Adds Later")
    }

    func testCountsUseTheRightHebrewForm() throws {
        let hebrew = try hebrewBundle(), locale = Locale(identifier: "he_IL")
        let counts = [1, 2, 5]
        XCTAssertEqual(counts.map { String(localized: "\($0) episodes", bundle: hebrew, locale: locale) }, ["פרק אחד", "שני פרקים", "5 פרקים"])
        XCTAssertEqual(
            counts.map { String(localized: "Removed \($0) episodes", bundle: hebrew, locale: locale) },
            ["הוסר פרק אחד", "הוסרו שני פרקים", "הוסרו 5 פרקים"]
        )
        XCTAssertEqual(counts.map { String(localized: "\($0)d", bundle: hebrew, locale: locale) }, ["אתמול", "לפני יומיים", "לפני 5 ימים"])
        let following = counts.map { String(localized: "Following \("Show"), with \($0) episodes.", bundle: hebrew, locale: locale) }
        for (text, count) in zip(following, ["פרק אחד", "שני פרקים", "5 פרקים"]) {
            XCTAssertTrue(text.contains("Show") && text.contains(count), text)
        }
    }

    func testEnglishCountsAreUnchanged() {
        XCTAssertEqual([1, 2].map { String(localized: "\($0) episodes") }, ["1 episode", "2 episodes"])
        XCTAssertEqual([1, 2].map { String(localized: "\($0) new episodes") }, ["1 new episode", "2 new episodes"])
        XCTAssertEqual(String(localized: "Because you've finished \(1) episodes of \("Show")."), "Because you've finished 1 episode of Show.")
        XCTAssertEqual(QueueTimeFormat.timeLeft(60 * 134), "2 h 14 min left")
        XCTAssertEqual(ShareUnavailableReason.notFound.message(isEpisode: true), "Apple Podcasts has no match for this episode.")
    }

    // MARK: - Reading catalogs

    private func hebrewBundle() throws -> Bundle {
        try XCTUnwrap(Bundle.main.path(forResource: "he", ofType: "lproj").flatMap(Bundle.init(path:)))
    }

    private func catalog(_ name: String) throws -> [String: [String: Any]] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent(name + ".xcstrings"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(json["strings"] as? [String: [String: Any]])
    }

    /// Every string in a localization, however deep: plain, plural, substituted, or a set of phrases.
    private static func units(in node: Any?) -> [(state: String, values: [String])] {
        guard let node = node as? [String: Any] else { return [] }
        return node.flatMap { key, value -> [(state: String, values: [String])] in
            guard key == "stringUnit" || key == "stringSet", let unit = value as? [String: Any] else { return units(in: value) }
            let values = unit["values"] as? [String] ?? [unit["value"] as? String ?? ""]
            return [(unit["state"] as? String ?? "", values)]
        }
    }

    private static func isPlural(_ node: [String: Any]) -> Bool { !pluralForms(in: node).isEmpty }

    private static func pluralForms(in node: Any?) -> [Set<String>] {
        guard let node = node as? [String: Any] else { return [] }
        if let plural = node["plural"] as? [String: Any] { return [Set(plural.keys)] }
        return node.values.flatMap { pluralForms(in: $0) }
    }

    private static func specifiers(_ english: [String: Any], key: String) -> Set<String> {
        guard let unit = english["stringUnit"] as? [String: Any], let value = unit["value"] as? String else {
            if let set = english["stringSet"] as? [String: Any], let first = (set["values"] as? [String])?.first {
                return specifiers(in: first)
            }
            return specifiers(in: key)
        }
        return specifiers(in: value)
    }

    /// "1@", "2lld", "#@episodes@", "${applicationName}": each value with its position, whether or not it's written out.
    private static func specifiers(in text: String) -> Set<String> {
        var next = 0
        return Set(text.matches(of: /%(?:(\d+)\$)?(#@\w+@|@|lld|ld|d)|\$\{\w+\}/).map { match in
            guard let kind = match.output.2 else { return String(match.output.0) }
            if kind.hasPrefix("#") { next += 1; return String(kind) }
            next += 1
            return "\(match.output.1.map(String.init) ?? String(next))\(kind)"
        })
    }
}
