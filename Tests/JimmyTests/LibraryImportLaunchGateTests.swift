import XCTest
@testable import Jimmy
import JimmyKit

/// A simulator can cover what Jimmy does with inputs, without reading anybody's actual library.
/// This does not exercise Apple Podcasts' side of the shortcut, Files, or the OS Paste permission.
@MainActor
final class LibraryImportLaunchGateTests: XCTestCase {
    func testShortcutHandoffAndPasteEachAddTheExpectedShow() async throws {
        let shortcutModel = try model()
        var parts = URLComponents(string: "jimmy://import")!
        parts.queryItems = [URLQueryItem(name: "text", value: ImportLaunchGateFixture.feedURL.absoluteString)]
        let text = try XCTUnwrap(Onboarding.importText(from: try XCTUnwrap(parts.url)))
        let shortcut = LibraryImportSession()
        await shortcut.run(pastedText: text, fromShortcut: true, model: shortcutModel)
        XCTAssertEqual(shortcut.phase, .finished)
        XCTAssertEqual(shortcut.addedCount, 1)
        XCTAssertEqual(shortcut.notFoundCount, 0)
        let shortcutStore = try XCTUnwrap(shortcutModel.readyStore)
        let shortcutPodcasts = try await shortcutStore.subscriptionsForRefresh()
        XCTAssertEqual(shortcutPodcasts.map(\.feedURL), [ImportLaunchGateFixture.feedURL])

        let pasteModel = try model()
        let pasted = LibraryImportSession()
        await pasted.run(pastedText: " \(ImportLaunchGateFixture.feedURL.absoluteString)\n", model: pasteModel)
        XCTAssertEqual(pasted.phase, .finished)
        XCTAssertEqual(pasted.addedCount, 1)
        XCTAssertEqual(pasted.notFoundCount, 0)
        let pasteStore = try XCTUnwrap(pasteModel.readyStore)
        let pastedPodcasts = try await pasteStore.subscriptionsForRefresh()
        XCTAssertEqual(pastedPodcasts.map(\.title), ["Fixture Podcast"])
    }

    func testChosenPodcastExportFileWritesPlayedProgressQueueAndUnplayed() async throws {
        let model = try model()
        let directory = try temporaryDirectory()
        let selectedFile = directory.appendingPathComponent("Listening History.json")
        let export = """
        {"format":"podcast-export history 1",
         "shows":[{"id":"show","title":"Fixture Podcast","feed_url":"\(ImportLaunchGateFixture.feedURL.absoluteString)","following":true}],
         "episodes":[
           {"podcast_id":"show","title":"Fully played","position_seconds":300,"finished":true,"saved":false},
           {"podcast_id":"show","title":"Halfway through","position_seconds":107,"finished":false,"saved":false}
         ]}
        """
        try Data(export.utf8).write(to: selectedFile)
        let session = LibraryImportSession()
        await session.run(files: [selectedFile], model: model)
        XCTAssertEqual(session.phase, .finished)
        XCTAssertEqual(session.addedCount, 1)
        XCTAssertEqual(session.playedCount, 1)
        XCTAssertEqual(session.inProgressCount, 1)
        XCTAssertEqual(session.queuedCount, 1)

        let store = try XCTUnwrap(model.readyStore)
        let podcasts = try await store.subscriptionsForRefresh()
        let show = try XCTUnwrap(podcasts.first)
        XCTAssertEqual(podcasts.map(\.title), ["Fixture Podcast"])
        let episodes = try await store.episodes(podcastID: show.id)
        let finished = try XCTUnwrap(episodes.first { $0.title == "Fully played" })
        let started = try XCTUnwrap(episodes.first { $0.title == "Halfway through" })
        let finishedProgress = try await store.progress(for: finished.id)
        let activeProgress = try await store.progress(for: started.id)
        XCTAssertEqual(finishedProgress?.isFinished, true)
        XCTAssertEqual(activeProgress?.isFinished, false)
        XCTAssertEqual(activeProgress?.position, 107)
        let queue = try await store.queue()
        XCTAssertEqual(queue.map(\.id), [started.id])
        let unplayed = try await store.episodes(matching: .unplayed)
        XCTAssertEqual(Set(unplayed.map(\.episode.title)), ["Halfway through", "Not started"])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func model() throws -> AppModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImportLaunchGateFixture.self]
        let fetcher = FeedFetcher(session: URLSession(configuration: config))
        return AppModel(databasePath: try temporaryDirectory().appendingPathComponent("db.sqlite").path,
                        feedFetcher: fetcher)
    }
}

private final class ImportLaunchGateFixture: URLProtocol, @unchecked Sendable {
    nonisolated static let feedURL = URL(string: "https://fixture.example.test/feed.xml")!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url == Self.feedURL,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let xml = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Fixture Podcast</title>
        <item><title>Fully played</title><enclosure url="https://fixture.example.test/finished.mp3" type="audio/mpeg" length="10"/><itunes:duration>300</itunes:duration></item>
        <item><title>Halfway through</title><enclosure url="https://fixture.example.test/started.mp3" type="audio/mpeg" length="10"/><itunes:duration>300</itunes:duration></item>
        <item><title>Not started</title><enclosure url="https://fixture.example.test/new.mp3" type="audio/mpeg" length="10"/><itunes:duration>300</itunes:duration></item>
        </channel></rss>
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(xml.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
