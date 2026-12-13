import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Settings' one export, Export Full Backup, writes the library it was asked to back up.
@MainActor
final class BackupExportTests: XCTestCase {
    override func tearDown() {
        AppModel.current = nil
        super.tearDown()
    }

    func testFullBackupHoldsTheSubscribedShowAndItsEpisodes() async throws {
        let feedXML = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0"><channel><title>Show</title>
              <item>
                <title>Episode 1</title>
                <enclosure url="https://example.com/audio/1.mp3" length="1000" type="audio/mpeg"/>
              </item>
            </channel></rss>
            """.utf8)
        LibraryStubURLProtocol.handler = { _ in .ok(feedXML) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AppModel(
            databasePath: directory.appendingPathComponent("jimmy.db").path,
            feedFetcher: FeedFetcher(session: URLSession(configuration: configuration))
        )
        AppModel.current = model
        _ = try await model.subscribe(feedURL: URL(string: "https://example.com/backup-feed.xml")!)

        let url = try await BackupService.shared.exportBackup()
        defer { try? FileManager.default.removeItem(at: url) }

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let podcasts = try XCTUnwrap(json["podcasts"] as? [[String: Any]])
        let episodes = try XCTUnwrap(json["episodes"] as? [[String: Any]])
        XCTAssertEqual(podcasts.count, 1)
        XCTAssertEqual(episodes.count, 1)
    }
}
