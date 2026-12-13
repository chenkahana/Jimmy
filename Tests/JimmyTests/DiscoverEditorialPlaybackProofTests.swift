import AVFoundation
import Foundation
import JimmyKit
import XCTest
@testable import Jimmy

/// Test-only technical proof. Not an approval, feature flag, catalog or production player.
@MainActor
final class DiscoverEditorialPlaybackProofTests: XCTestCase {
    private let feed = URL(string: "https://hackerpublicradio.org/hpr_mp3_rss.php")!
    private let publisherGUID = "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4790/hpr4790.mp3"
    private let enclosure = URL(string: "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4790/hpr4790.mp3")!

    func testExactPublisherIdentityAndIsolatedNativePlayback() async throws {
        // Fetch just the public feed. No library or listener information enters the request.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: feed)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.url?.absoluteString, feed.absoluteString)
        let items = try PublisherItems.parse(data)
        let matches = items.filter { $0.guid == publisherGUID }
        XCTAssertEqual(matches.count, 1, "GUID must be unique in the publisher feed")
        let exact = try XCTUnwrap(matches.first)
        XCTAssertEqual(exact.enclosures, [enclosure.absoluteString], "Never use a title, mirror or Store UUID to identify the source")
        guard matches.count == 1, exact.enclosures == [enclosure.absoluteString] else { return }

        let model = AppModel(databasePath: AppModel.temporaryDatabasePath())
        let store = try XCTUnwrap(model.readyStore)
        let subscribedFeed = URL(string: "https://example.test/subscribed.xml")!
        let episode = Episode(podcastID: FeedIDs.generatePodcastID(from: subscribedFeed), title: "Synthetic queued episode")
        _ = try await store.subscribe(feedURL: subscribedFeed, parsed: ParsedFeed(podcast: .init(title: "Synthetic followed show"), episodes: [episode]))
        try await store.enqueue(episode.id, at: 1)
        try await store.saveProgress(.init(episodeID: episode.id, position: 29))
        let queueBefore = try await store.queue().map(\.id)
        let followsBefore = try await store.podcasts().map(\.id)
        let progressBefore = try await store.progress(for: episode.id)
        XCTAssertEqual(queueBefore, [episode.id])
        XCTAssertEqual(followsBefore.count, 1)
        XCTAssertEqual(progressBefore?.position, 29)
        let restoreBefore = UserDefaults.standard.string(forKey: "lastPlayingEpisodeID")
        let mainPlayerEpisodeBefore = model.playback?.currentEpisode?.id

        // Prove AVFoundation can play the exact enclosure outside AppModel.play/Playback.load.
        // This test transport is intentionally muted and not registered with Jimmy's audio UI.
        let item = AVPlayerItem(url: enclosure)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        player.play()
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(18))
        while !(player.currentTime().seconds >= 1), item.status != .failed, clock.now < limit {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(item.status, .readyToPlay, "\(item.error?.localizedDescription ?? "AVPlayer did not become ready")")
        XCTAssertGreaterThanOrEqual(player.currentTime().seconds, 1, "Native playback clock must actually advance")
        player.pause()
        player.replaceCurrentItem(with: nil)

        let queueAfter = try await store.queue().map(\.id)
        let followsAfter = try await store.podcasts().map(\.id)
        let progressAfter = try await store.progress(for: episode.id)
        XCTAssertEqual(queueAfter, queueBefore)
        XCTAssertEqual(followsAfter, followsBefore)
        XCTAssertEqual(progressAfter, progressBefore)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "lastPlayingEpisodeID"), restoreBefore)
        XCTAssertEqual(model.playback?.currentEpisode?.id, mainPlayerEpisodeBefore)
    }
}

/// The app's existing parser intentionally drops RSS GUIDs. This bounded, read-only proof
/// reads only RSS item GUID and enclosure attributes and never expands external entities.
private nonisolated final class PublisherItems: NSObject, XMLParserDelegate {
    struct Item {
        var guid = ""
        var enclosures: [String] = []
    }

    private var stack: [String] = []
    private var item = Item()
    private var items: [Item] = []

    static func parse(_ data: Data) throws -> [Item] {
        guard data.count <= 8_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let delegate = PublisherItems()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw parser.parserError ?? CocoaError(.fileReadCorruptFile) }
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        stack.append(elementName)
        if stack == ["rss", "channel", "item"] { item = Item() }
        if stack == ["rss", "channel", "item", "enclosure"], let url = attributeDict["url"] {
            item.enclosures.append(url)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if stack == ["rss", "channel", "item", "guid"] { item.guid.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if stack == ["rss", "channel", "item"] { items.append(item) }
        stack.removeLast()
    }
}
