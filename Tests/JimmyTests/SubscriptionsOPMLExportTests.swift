import JimmyKit
import XCTest
@testable import Jimmy

/// Settings' "Export Subscriptions (OPML)": every followed show in the `Store` goes into a dated
/// OPML 2.0 file for the share sheet.
@MainActor
final class SubscriptionsOPMLExportTests: XCTestCase {
    func testExportWritesADatedOPML2FileListingEveryFollowedShow() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SubscriptionsOPMLExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        let store = try XCTUnwrap(model.readyStore)
        let shows = [
            JimmyKit.Podcast(title: "Daily News", cleanTitle: "Daily News", author: "A",
                             feedURL: URL(string: "https://example.com/daily.xml")!),
            JimmyKit.Podcast(title: "Tech & <Talk>", cleanTitle: "Tech & <Talk>", author: "B",
                             feedURL: URL(string: "https://example.com/tech.xml")!)
        ]
        try await store.restore(podcasts: shows, episodes: [], progress: [], bookmarks: [])
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12)))

        let url = try await SettingsViewModel.exportSubscriptions(from: store, on: date)

        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, "Jimmy Subscriptions 2026-12-13.opml")
        let data = try Data(contentsOf: url)
        let xml = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(xml.contains("<opml version=\"2.0\">"), xml)
        XCTAssertTrue(xml.contains("type=\"rss\""), xml)
        let parsed = try OPMLParser.parse(data: data)
        XCTAssertEqual(Set(parsed.feeds.map(\.feedURL)), Set(shows.map(\.feedURL)))
        XCTAssertEqual(Set(parsed.feeds.compactMap(\.title)), Set(shows.map(\.title)))

        let second = try await SettingsViewModel.exportSubscriptions(from: store, on: date)
        addTeardownBlock { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        XCTAssertNotEqual(second, url, "a second export must not overwrite a file that may still be shared")
    }
}
