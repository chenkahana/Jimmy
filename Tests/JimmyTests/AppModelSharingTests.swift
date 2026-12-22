import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Sharing from the app's side: what's fetched, what's saved, and that only one public link comes back.
@MainActor
final class AppModelSharingTests: XCTestCase {
    private nonisolated static let feedURL = URL(string: "https://feeds.example.com/show")!
    private nonisolated static let audioURL = "https://cdn.example.com/one.mp3"

    override func tearDown() {
        LibraryStubURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeModel(_ handler: @escaping @Sendable (URLRequest) -> LibraryStubURLProtocol.Response) throws -> AppModel {
        LibraryStubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Sharing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return AppModel(
            databasePath: directory.appendingPathComponent("jimmy.db").path,
            feedFetcher: FeedFetcher(session: session),
            shareLinkResolver: ShareLinkResolver(directory: PodcastDirectory(session: session))
        )
    }

    private nonisolated static func feed(block: Bool = false) -> LibraryStubURLProtocol.Response {
        .ok(Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>The Show</title>
        <link>https://example.com</link>\(block ? "<itunes:block>yes</itunes:block>" : "")
        <item><title>Pilot</title><guid isPermaLink="false">a</guid><link>https://example.com/pilot</link>
        <enclosure url="\(audioURL)" type="audio/mpeg"/></item></channel></rss>
        """.utf8))
    }

    private nonisolated static func apple(_ request: URLRequest) -> LibraryStubURLProtocol.Response {
        let results = request.url?.path == "/search"
            ? #"{"collectionId":7,"artistName":"A","collectionName":"The Show","feedUrl":"\#(feedURL)","trackCount":1,"primaryGenreName":"News"}"#
            : #"{"kind":"podcast-episode","collectionId":7,"trackId":71,"trackName":"Pilot","episodeGuid":"a","#
                + #""trackViewUrl":"https://podcasts.apple.com/us/podcast/pilot/id7?i=71&uo=4"}"#
        return .ok(Data(#"{"results":[\#(results)]}"#.utf8))
    }

    private func onlyEpisode(of podcast: JimmyKit.Podcast, in model: AppModel) async throws -> JimmyKit.Episode {
        let episodes = try await model.readyStore?.episodes(podcastID: podcast.id)
        return try XCTUnwrap(episodes?.first)
    }

    func testAFollowedShowAndEpisodeShareTheirSavedPublisherLinksOffline() async throws {
        let model = try makeModel { _ in Self.feed() }
        let podcast = try await model.subscribe(feedURL: Self.feedURL)
        let episode = try await onlyEpisode(of: podcast, in: model)
        LibraryStubURLProtocol.handler = { _ in .httpError(statusCode: 503) }

        let show = await model.shareLink(for: .show(podcast.asLegacyPodcast()), source: .rss)
        XCTAssertEqual(show.resolution, .link(Self.feedURL))
        let shared = await model.shareLink(for: .episode(episode), source: .rss)
        XCTAssertEqual(shared.resolution, .link(URL(string: "https://example.com/pilot")!))
    }

    func testAnAppleEpisodeLinkIsSavedForNextTime() async throws {
        let model = try makeModel { $0.url?.host == "itunes.apple.com" ? Self.apple($0) : Self.feed() }
        let podcast = try await model.subscribe(feedURL: Self.feedURL)
        let episode = try await onlyEpisode(of: podcast, in: model)
        let expected = ShareResolution.link(URL(string: "https://podcasts.apple.com/us/podcast/pilot/id7?i=71")!)

        let first = await model.shareLink(for: .episode(episode), source: .applePodcasts)
        XCTAssertEqual(first.resolution, expected)
        LibraryStubURLProtocol.handler = { _ in .httpError(statusCode: 503) }
        let second = await model.shareLink(for: .episode(episode), source: .applePodcasts)
        XCTAssertEqual(second.resolution, expected)
    }

    func testAPreviewReadsItsFeedAndSavesNothing() async throws {
        let model = try makeModel { _ in Self.feed() }
        let preview = try await model.previewPodcast(feedURL: Self.feedURL)
        let episode = try XCTUnwrap(preview.episodes.first)

        let outcome = await model.shareLink(for: .episode(episode, show: preview.podcast.asLegacyPodcast()), source: .rss)
        XCTAssertEqual(outcome.resolution, .link(URL(string: "https://example.com/pilot")!))
        XCTAssertFalse(outcome.isStored)
        let saved = try await model.readyStore?.podcast(id: preview.podcast.id)
        XCTAssertNil(saved)
    }

    func testAnUnlistedFeedIsNotSharedEvenWhenItCannotBeRead() async throws {
        let model = try makeModel { _ in Self.feed(block: true) }
        let show = try await model.previewPodcast(feedURL: Self.feedURL).podcast.asLegacyPodcast()

        let read = await model.shareLink(for: .show(show), source: .rss)
        XCTAssertEqual(read.resolution, .unavailable(.notPublic, alternatives: []))
        XCTAssertFalse(read.canFindOnApple)
        LibraryStubURLProtocol.handler = { _ in .httpError(statusCode: 503) }
        let unread = await model.shareLink(for: .show(show), source: .rss)
        XCTAssertEqual(unread.resolution, .unavailable(.feedUnreachable, alternatives: []))
    }

    func testASpotifyLinkTheListenerAddsIsUsedAndTheChoiceIsNeverSilent() async throws {
        let model = try makeModel { _ in Self.feed() }
        let podcast = try await model.subscribe(feedURL: Self.feedURL)
        let target = ShareTarget.episode(try await onlyEpisode(of: podcast, in: model))

        let missing = await model.shareLink(for: target, source: .spotify)
        guard case .unavailable(.noSpotifyLink, let alternatives) = missing.resolution else {
            return XCTFail("expected no Spotify link, got \(missing.resolution)")
        }
        XCTAssertEqual(alternatives.map(\.title), ["Episode Web Page", "Show Website", "Show RSS Feed"])
        XCTAssertFalse(alternatives.contains { $0.url.absoluteString == Self.audioURL })
        XCTAssertTrue(missing.canFindOnApple)

        let link = URL(string: "https://open.spotify.com/episode/2MAi0BvDc6GTFvKFPXnkCL")!
        let wrongKind = await model.saveSpotifyLink(URL(string: "https://open.spotify.com/show/2MAi0BvDc6GTFvKFPXnkCL")!, for: target)
        XCTAssertFalse(wrongKind)
        let saved = await model.saveSpotifyLink(link, for: target)
        XCTAssertTrue(saved)
        let found = await model.shareLink(for: target, source: .spotify)
        XCTAssertEqual(found.resolution, .link(link))
    }
}
