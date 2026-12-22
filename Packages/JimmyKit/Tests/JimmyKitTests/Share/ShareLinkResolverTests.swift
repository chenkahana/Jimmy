import Foundation
import Testing
@testable import JimmyKit

/// In `StubbedNetworkTests` because they share its stubbed network.
extension StubbedNetworkTests {
    private static let feed = "https://feeds.example.com/show"
    private static let audio = "https://cdn.example.com/one.mp3"

    private func item(
        feed: String = Self.feed, links: ShowShareLinks = ShowShareLinks(), episode: EpisodeShareLinks? = nil,
        title: String = "Pilot"
    ) -> ShareItem {
        ShareItem(
            showTitle: "The Show", feedURL: URL(string: feed)!, showLinks: links,
            episode: episode.map {
                .init(episode: Episode(title: title, audioURL: URL(string: Self.audio), publishedDate: Date(timeIntervalSince1970: 1_700_000_000)),
                      links: $0)
            }
        )
    }

    private static func shows(_ shows: [(id: Int, feed: String)]) -> StubResponse {
        let results = shows.map {
            #"{"collectionId":\#($0.id),"artistName":"A","collectionName":"The Show","feedUrl":"\#($0.feed)","trackCount":3,"primaryGenreName":"News"}"#
        }
        return .ok(data: Data(#"{"results":[\#(results.joined(separator: ","))]}"#.utf8))
    }

    private static func episodes(_ episodes: [(id: Int, title: String, guid: String?)], show: Int = 7) -> StubResponse {
        let results = episodes.map { episode in
            let guid = episode.guid.map { #","episodeGuid":"\#($0)""# } ?? ""
            return #"{"kind":"podcast-episode","collectionId":\#(show),"trackId":\#(episode.id),"trackName":"\#(episode.title)","# +
                #""releaseDate":"2023-11-14T22:13:20Z","episodeUrl":"https://other.example.com/\#(episode.id).mp3","# +
                #""trackViewUrl":"https://podcasts.apple.com/us/podcast/x/id\#(show)?i=\#(episode.id)&uo=4"\#(guid)}"#
        }
        return .ok(data: Data(#"{"results":[{"kind":"podcast","collectionId":\#(show)},\#(results.joined(separator: ","))]}"#.utf8))
    }

    /// Answers a search with `shows` and a lookup with `episodes`, and records each address asked for.
    private func stub(shows: StubResponse, episodes: StubResponse = .status(404)) -> LockedBox<[String]> {
        let asked = LockedBox<[String]>([])
        StubURLProtocol.handler = { request in
            let address = request.url?.absoluteString ?? ""
            asked.set(asked.get() + [address])
            return address.contains("/search") ? shows : episodes
        }
        return asked
    }

    private func resolver(now: @escaping @Sendable () -> Date = { Date() }) -> ShareLinkResolver {
        ShareLinkResolver(directory: PodcastDirectory(session: .stubbed()), now: now)
    }

    private func link(_ string: String) -> ShareResolution { .link(URL(string: string)!) }

    private func reason(_ resolution: ShareResolution) -> ShareUnavailableReason? {
        if case .unavailable(let reason, _) = resolution { reason } else { nil }
    }

    // MARK: - Apple Podcasts

    @Test func appleShowIsTheOneWithTheSameFeedNotTheFirstHit() async {
        let asked = stub(shows: Self.shows([(1, "https://feeds.example.com/another"), (7, "http://feeds.example.com/show/")]))
        let result = await resolver().resolve(item(), source: .applePodcasts)
        #expect(result.resolution == link("https://podcasts.apple.com/podcast/id7"))
        #expect(result.appleID == 7)
        // The show's name is all that leaves the device; not its feed.
        #expect(asked.get().allSatisfy { !$0.contains("feeds.example.com") })
    }

    @Test func appleShowMatchesAFeedThePublisherMoved() async {
        _ = stub(shows: Self.shows([(7, "https://new.example.com/show")]))
        let moved = ShowShareLinks(movedFeedURL: URL(string: "https://new.example.com/show"))
        #expect(await resolver().resolve(item(links: moved), source: .applePodcasts).appleID == 7)
    }

    @Test func aTitleAloneIsNoMatchAndIsNotAskedAgainForAWhile() async {
        let asked = stub(shows: Self.shows([(1, "https://feeds.example.com/another")]))
        let clock = LockedBox(Date(timeIntervalSince1970: 0))
        let resolver = resolver(now: { clock.get() })
        #expect(reason(await resolver.resolve(item(), source: .applePodcasts).resolution) == .notFound)
        #expect(reason(await resolver.resolve(item(), source: .applePodcasts).resolution) == .notFound)
        #expect(asked.get().count == 1)
        clock.set(Date(timeIntervalSince1970: 601))
        _ = await resolver.resolve(item(), source: .applePodcasts)
        #expect(asked.get().count == 2)
    }

    @Test func twoListingsForOneFeedAreAmbiguous() async {
        _ = stub(shows: Self.shows([(7, Self.feed), (8, Self.feed)]))
        #expect(reason(await resolver().resolve(item(), source: .applePodcasts).resolution) == .ambiguous)
    }

    @Test func appleEpisodeIsTheOneWithTheSameGUIDAmongEqualTitles() async {
        _ = stub(shows: Self.shows([(7, Self.feed)]), episodes: Self.episodes([(70, "Pilot", "a"), (71, "Pilot", "b")]))
        let result = await resolver().resolve(item(episode: .init(guid: "b")), source: .applePodcasts)
        #expect(result.resolution == link("https://podcasts.apple.com/us/podcast/x/id7?i=71"))
        #expect(result.appleEpisodeURL != nil)
    }

    @Test func aDifferentGUIDIsNoMatchEvenWithTheSameTitleAndDate() async {
        _ = stub(shows: Self.shows([(7, Self.feed)]), episodes: Self.episodes([(70, "Pilot", "a")]))
        let resolution = await resolver().resolve(item(episode: .init(guid: "z")), source: .applePodcasts).resolution
        guard case .unavailable(.notFound, let alternatives) = resolution else {
            Issue.record("expected no match, got \(resolution)")
            return
        }
        // The show it did find is offered, named as the show.
        #expect(alternatives.first == ShareAlternative(title: "Show on Apple Podcasts", url: URL(string: "https://podcasts.apple.com/podcast/id7")!))
    }

    @Test func titleAndDateAloneCannotPickAnAppleEpisode() async {
        _ = stub(shows: Self.shows([(7, Self.feed)]), episodes: Self.episodes([(70, "pilot", nil)]))
        #expect(reason(await resolver().resolve(item(episode: .init()), source: .applePodcasts).resolution) == .notFound)
    }

    @Test func withoutAGUIDOnlyTheExactEnclosureMatches() async throws {
        _ = stub(shows: Self.shows([(7, Self.feed)]), episodes: Self.episodes([(70, "Pilot", nil), (71, "Pilot", nil)]))
        var request = item(episode: .init())
        request.episode?.episode.audioURL = try #require(URL(string: "https://other.example.com/71.mp3"))
        #expect(await resolver().resolve(request, source: .applePodcasts).resolution
            == link("https://podcasts.apple.com/us/podcast/x/id7?i=71"))
    }

    @Test func savedAppleLinksNeedNoLookup() async {
        let asked = stub(shows: .status(500))
        let saved = URL(string: "https://podcasts.apple.com/us/podcast/x/id7?i=71")!
        let result = await resolver().resolve(
            item(links: .init(appleID: 7), episode: .init(guid: "b", appleURL: saved)), source: .applePodcasts
        )
        #expect(result.resolution == .link(saved))
        #expect(result.appleID == nil)
        #expect(result.appleEpisodeURL == nil)
        #expect(asked.get().isEmpty)
    }

    @Test func rateLimitsAndBeingOfflineSaySo() async {
        for status in [403, 429] {
            _ = stub(shows: .status(status))
            #expect(reason(await resolver().resolve(item(), source: .applePodcasts).resolution) == .rateLimited)
        }
        let asked = stub(shows: StubResponse(outcome: .failure(URLError(.notConnectedToInternet))))
        let resolver = resolver()
        #expect(reason(await resolver.resolve(item(), source: .applePodcasts).resolution) == .offline)
        let requests = asked.get().count
        // Not remembered: the connection may be back.
        _ = await resolver.resolve(item(), source: .applePodcasts)
        #expect(asked.get().count > requests)
    }

    // MARK: - Private feeds

    @Test(arguments: ShareSource.allCases)
    func aPrivateFeedIsNeitherSharedNorLookedUp(source: ShareSource) async {
        let asked = stub(shows: Self.shows([(7, Self.feed)]))
        let page = URL(string: "https://example.com/one")!
        let personal = item(feed: "https://feeds.example.com/show?token=abc", links: .init(siteURL: page), episode: .init(pageURL: page))
        let unlisted = item(links: .init(siteURL: page, isUnlisted: true, appleID: 7), episode: .init(pageURL: page, appleURL: page))
        for item in [personal, unlisted] {
            let resolution = await resolver().resolve(item, source: source).resolution
            #expect(resolution == .unavailable(source == .spotify ? .noSpotifyLink : .notPublic, alternatives: []))
        }
        #expect(asked.get().isEmpty)
    }

    // MARK: - RSS and Spotify

    @Test func rssSharesTheFeedForAShowAndThePageForAnEpisode() async {
        let asked = stub(shows: .status(500))
        #expect(await resolver().resolve(item(feed: "feed://feeds.example.com/show"), source: .rss).resolution == link(Self.feed))
        let page = URL(string: "https://example.com/one")!
        #expect(await resolver().resolve(item(episode: .init(pageURL: page)), source: .rss).resolution == .link(page))
        #expect(asked.get().isEmpty)
    }

    @Test(arguments: [nil, "https://example.com/", Self.audio])
    func anEpisodeWithoutItsOwnPageOffersShowLinksNamedAsSuch(page: String?) async {
        let item = item(links: .init(siteURL: URL(string: "https://example.com")), episode: .init(pageURL: page.flatMap { URL(string: $0) }))
        #expect(await resolver().resolve(item, source: .rss).resolution == .unavailable(.noEpisodePage, alternatives: [
            ShareAlternative(title: "Show Website", url: URL(string: "https://example.com")!),
            ShareAlternative(title: "Show RSS Feed", url: URL(string: Self.feed)!)
        ]))
    }

    @Test func aFeedNamedAsTheShowsWebsiteIsStillLabelledAFeed() async {
        let item = item(links: .init(siteURL: URL(string: Self.feed + "/")), episode: .init())
        #expect(await resolver().resolve(item, source: .rss).resolution == .unavailable(.noEpisodePage, alternatives: [
            ShareAlternative(title: "Show RSS Feed", url: URL(string: Self.feed)!)
        ]))
    }

    @Test func rssDoesNotSilentlySwitchToAProviderNamedInTheFeed() async throws {
        let spotify = try #require(URL(string: "https://open.spotify.com/episode/2MAi0BvDc6GTFvKFPXnkCL"))
        let apple = try #require(URL(string: "https://podcasts.apple.com./us/podcast/x/id7?i=70"))
        for page in [spotify, apple] {
            let request = item(episode: .init(pageURL: page, spotifyURL: spotify))
            let resolution = await resolver().resolve(request, source: .rss).resolution
            guard case .unavailable(.noEpisodePage, let alternatives) = resolution else {
                Issue.record("expected explicit alternatives, got \(resolution)")
                continue
            }
            #expect(alternatives.contains(ShareAlternative(title: "Episode on Spotify", url: spotify)))
            #expect(await resolver().resolve(request, source: .spotify).resolution == .link(spotify))
        }
    }

    @Test func aSpotifyShowLinkIsOfferedButNeverPassedOffAsTheEpisode() async {
        let show = URL(string: "https://open.spotify.com/show/2MAi0BvDc6GTFvKFPXnkCL")!
        #expect(await resolver().resolve(item(links: .init(spotifyURL: show)), source: .spotify).resolution == .link(show))
        let resolution = await resolver().resolve(item(links: .init(spotifyURL: show), episode: .init()), source: .spotify).resolution
        guard case .unavailable(.noSpotifyLink, let alternatives) = resolution else {
            Issue.record("expected no link, got \(resolution)")
            return
        }
        #expect(alternatives.first == ShareAlternative(title: "Show on Spotify", url: show))
    }
}
