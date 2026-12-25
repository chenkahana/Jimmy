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

    func testABackupRestoresOntoAnEpisodeWithAnotherAudioAddressAndNoDate() async throws {
        @Sendable func feed(_ token: Int) -> LibraryStubURLProtocol.Response {
            .ok(Data("""
                <rss version="2.0"><channel><title>Show</title><item><title>One</title><guid>g1</guid>
                <enclosure url="https://example.com/1.mp3?t=\(token)" type="audio/mpeg"/></item></channel></rss>
                """.utf8))
        }
        func makeModel() throws -> AppModel {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [LibraryStubURLProtocol.self]
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("BackupExportTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path,
                            feedFetcher: FeedFetcher(session: URLSession(configuration: configuration)))
        }
        let feedURL = URL(string: "https://example.com/backup-guid.xml")!
        LibraryStubURLProtocol.handler = { _ in feed(1) }
        let source = try makeModel()
        AppModel.current = source
        let show = try await source.subscribe(feedURL: feedURL)
        let sourceStore = try XCTUnwrap(source.readyStore)
        let sourceEpisodes = try await sourceStore.episodes(podcastID: show.id)
        try await sourceStore.saveProgress(Progress(episodeID: sourceEpisodes[0].id, position: 40, duration: 100, isFinished: false))
        let url = try await BackupService.shared.exportBackup()
        defer { try? FileManager.default.removeItem(at: url) }

        LibraryStubURLProtocol.handler = { _ in feed(2) }
        let target = try makeModel()
        AppModel.current = target
        _ = try await target.subscribe(feedURL: feedURL)
        _ = try await BackupService.shared.importBackup(from: url)

        let store = try XCTUnwrap(target.readyStore)
        let episodes = try await store.episodes(podcastID: show.id)
        XCTAssertEqual(episodes.map { $0.audioURL?.query }, ["t=2"])
        let progress = try await store.progress(for: episodes[0].id)
        XCTAssertEqual(progress?.position, 40)
    }
}
