import Foundation
import Testing
@testable import JimmyKit

struct DiscoverRecommendationAdapterTests {
    private typealias Adapter = DiscoverRecommendationAdapter
    private typealias Ranker = DiscoverEpisodeRanker
    // Fixed UTC clock so these tests never use the public catalog or drift with today's date.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func eligibleSnapshotRanksAndProjectsTypedCards() throws {
        var second = episode(guid: "second", feed: "https://two.example.test/feed", editorialRank: 2)
        second["topicEvidence"] = ["science": 1] // Description-only is not recommendation evidence.
        let data = try snapshot(episodes: [second, episode()])
        let personalized = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english,
                                          now: now, playbackVerified: true, taste: .init(selectedTopics: ["science"]))
        let forYou = try #require(personalized.section)
        #expect(forYou.shelf == .forYou)
        #expect(forYou.cards.map(\.reason) == [.selectedTopic("science")])
        #expect(forYou.cards.map(\.title) == ["Episode GUID"])
        #expect(forYou.cards.map(\.show) == ["Synthetic test publisher"])
        #expect(forYou.cards.first?.host == "Synthetic test host")
        #expect(forYou.cards.first?.licenseURL.absoluteString == "https://creativecommons.org/licenses/by-sa/4.0/")
        #expect(forYou.cards.first?.id == Ranker.EpisodeID(feed: "https://publisher.example.test/feed", guid: "GUID"))

        let fallback = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english, now: now, playbackVerified: true)
        let editorial = try #require(fallback.section)
        #expect(editorial.shelf == .editorial)
        #expect(editorial.cards.map(\.id.guid) == ["GUID", "second"])
        #expect(editorial.cards.map(\.reason) == [.editorial, .editorial])
    }

    @Test func missingClearanceEmptyAndOfflineDoNotRenderShelves() throws {
        let approved = try snapshot(episodes: [episode()])
        let unapproved = try snapshot(decision: "pending", episodes: [episode()])
        let empty = try snapshot(episodes: [])
        let expired = try snapshot(validUntil: "2026-12-01T00:00:00Z", episodes: [episode()])

        let cases: [(Data?, Bool, Adapter.HiddenReason)] = [
            (nil, true, .noApprovedSnapshot), (unapproved, true, .noApprovedSnapshot),
            (expired, true, .noApprovedSnapshot), (Data("invalid".utf8), true, .noApprovedSnapshot),
            (empty, true, .noEligibleEpisodes), (approved, false, .offline)
        ]
        for (data, isOnline, reason) in cases {
            let result = Adapter.present(approvedSnapshotData: data, isOnline: isOnline, language: .english, now: now, playbackVerified: true)
            #expect(result == .hidden(reason))
            #expect(result.section == nil)
        }
    }

    @Test func rejectsMissingProvenanceAndImportedPlayedOnlyExcludes() throws {
        let good = episode()
        var missingRights = episode(guid: "no-rights")
        missingRights["rightsReference"] = " "
        var noGUID = episode(guid: "")
        noGUID["publisherEpisodeReference"] = ""
        var unsafe = episode(guid: "unsafe")
        unsafe["enclosure"] = "http://publisher.example.test/unsafe.mp3"
        var trailer = episode(guid: "trailer")
        trailer["kind"] = "trailer"
        var noLanguage = episode(guid: "no-language")
        noLanguage["languageEvidence"] = ""
        var future = episode(guid: "future")
        future["publishedAt"] = "2199-01-01T00:00:00Z"
        var noMedia = episode(guid: "no-media")
        noMedia["mediaStatus"] = "unverified"
        let data = try snapshot(episodes: [good, missingRights, noGUID, unsafe, trailer, noLanguage, future, noMedia])
        let baseline = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english, now: now, playbackVerified: true)
        #expect(baseline.section?.cards.map(\.id.guid) == ["GUID"])
        #expect(baseline.section?.cards.map(\.reason) == [.editorial])

        let id = Ranker.EpisodeID(feed: "https://publisher.example.test/feed", guid: "GUID")
        let excluded = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english,
                                       now: now, playbackVerified: true, excluding: .init(played: [id]))
        #expect(excluded == .hidden(.noEligibleEpisodes))
        let unsupported = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .hebrew, now: now, playbackVerified: true)
        #expect(unsupported == .hidden(.noEligibleEpisodes))
    }

    @Test func normalizesFeedIdentityButDoesNotFoldPublisherGUIDs() throws {
        let first = episode()
        let repeated = episode(feed: "https://publisher.example.test/feed")
        let caseDistinct = episode(guid: "guid", feed: "https://publisher.example.test/feed")
        let data = try snapshot(episodes: [first, repeated, caseDistinct])
        let result = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english, now: now, playbackVerified: true)
        #expect(result.section?.cards.map(\.id.guid) == ["guid"])
    }

    @Test func pilotRequiresExplicitOptInEnglishAndVerifiedProductionPlayback() throws {
        var pilot = episode()
        pilot["topicEvidence"] = [Adapter.pilotTopic: 3]
        let data = try snapshot(scope: "englishTopicPilot", episodes: [pilot])
        let notOptedIn = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english,
                                         now: now, playbackVerified: true)
        let unverified = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english,
                                         now: now, playbackVerified: false, pilotOptIn: true)
        let selected = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .english,
                                       now: now, playbackVerified: true, pilotOptIn: true)
        let hebrew = Adapter.present(approvedSnapshotData: data, isOnline: true, language: .hebrew,
                                     now: now, playbackVerified: true, pilotOptIn: true)
        #expect(notOptedIn == .hidden(.notOptedIn))
        #expect(unverified == .hidden(.playbackUnverified))
        #expect(hebrew.section == nil)
        #expect(selected.section?.shelf == .topicPilot)
        #expect(selected.section?.cards.map(\.reason) == [.selectedTopic(Adapter.pilotTopic)])

        let wrongScope = try snapshot(episodes: [pilot])
        let wrongScopeResult = Adapter.present(approvedSnapshotData: wrongScope, isOnline: true, language: .english,
                                               now: now, playbackVerified: true, requiredScope: .englishTopicPilot)
        #expect(wrongScopeResult == .hidden(.noApprovedSnapshot))
        let multiple = try snapshot(scope: "englishTopicPilot", episodes: [pilot, pilot])
        let tooMany = Adapter.present(approvedSnapshotData: multiple, isOnline: true, language: .english,
                                      now: now, playbackVerified: true, pilotOptIn: true)
        #expect(tooMany == .hidden(.noEligibleEpisodes))
    }

    @Test func editorialMediaGateRequiresPinnedUnalteredBytesBeforeRanking() throws {
        var unknown = episode(guid: "unknown", editorialRank: 1)
        unknown["mediaBytes"] = 10
        unknown["mediaSHA256"] = "invalid"
        var unsafeRedirect = episode(guid: "unsafe", editorialRank: 2)
        unsafeRedirect["mediaBytes"] = 10
        unsafeRedirect["mediaSHA256"] = String(repeating: "a", count: 64)
        unsafeRedirect["mediaRedirectURL"] = "http://delivery.example.test/audio.mp3"
        var verified = episode(guid: "verified", editorialRank: 3)
        verified["mediaBytes"] = 20
        verified["mediaSHA256"] = String(repeating: "b", count: 64)
        verified["mediaRedirectURL"] = "https://delivery.example.test/exact.mp3"
        verified["duration"] = 1e30  // Never send a near-infinite duration to the formatter.
        let data = try snapshot(episodes: [unknown, unsafeRedirect, verified])
        let section = try #require(Adapter.present(
            approvedSnapshotData: data, isOnline: true, language: .english, now: now,
            playbackVerified: true, requiredScope: .editorial, requirePinnedMedia: true
        ).section)
        #expect(section.cards.map(\.id.guid) == ["verified"])
        let card = try #require(section.cards.first)
        #expect(card.mediaReceipt?.byteCount == 20)
        #expect(card.mediaReceipt?.expectedRedirect?.absoluteString == "https://delivery.example.test/exact.mp3")
        #expect(card.duration == nil)
        #expect(section.excludingCards(withIDs: [card.id]).cards.isEmpty)
    }

    @Test func exactPublisherIdentityDoesNotUseAliasedEnclosureIDs() throws {
        let section = try #require(Adapter.present(
            approvedSnapshotData: try snapshot(episodes: [episode()]), isOnline: true, language: .english,
            now: now, playbackVerified: true, requiredScope: .editorial
        ).section)
        let card = try #require(section.cards.first)
        let feed = card.canonicalFeed
        let expected = card.enclosure
        let other = try #require(URL(string: "https://audio.example.test/other.mp3"))
        let sharedID = UUID()
        let first = Episode(id: sharedID, title: "Same title", audioURL: expected)
        let second = Episode(id: sharedID, title: "Same title", audioURL: expected)
        let changed = Episode(title: "Same title", audioURL: other)
        func parsed(_ rows: [Episode], guids: [String?]) -> ParsedFeed {
            ParsedFeed(podcast: .init(), episodes: rows, guids: [sharedID: "OTHER"], publisherItemGUIDs: guids)
        }
        let one = parsed([first], guids: ["GUID"])
        #expect(DiscoverEditorialIdentity.matches(card, source: feed, parsed: one))
        let wrongOrigin = try #require(URL(string: "https://mirror.example.test/feed"))
        #expect(!DiscoverEditorialIdentity.matches(card, source: wrongOrigin, parsed: one))
        #expect(!DiscoverEditorialIdentity.matches(card, source: feed, parsed: parsed([first], guids: ["guid"])))
        #expect(!DiscoverEditorialIdentity.matches(card, source: feed, parsed: parsed([changed], guids: ["GUID"])))
        #expect(!DiscoverEditorialIdentity.matches(card, source: feed, parsed: parsed([changed, first], guids: ["GUID", "GUID"])))
        #expect(!DiscoverEditorialIdentity.matches(card, source: feed, parsed: parsed([first], guids: [])))
        let aliased = parsed([first, second, changed], guids: ["GUID", "OTHER", nil])
        #expect(DiscoverEditorialIdentity.matches(card, source: feed, parsed: aliased))
    }

    @Test func parserPreservesEditorialIdentityBeforeEnclosureIDsAlias() throws {
        var row = episode()
        row["enclosure"] = "https://audio.example.test/shared.mp3?a=1&b=2"
        let section = try #require(Adapter.present(
            approvedSnapshotData: try snapshot(episodes: [row]), isOnline: true, language: .english,
            now: now, playbackVerified: true, requiredScope: .editorial
        ).section)
        let card = try #require(section.cards.first)
        // Static, explicitly encoded RSS, parsed once. The selector assertions above don't depend
        // on a parser round-trip per case, but the production parser-to-selector path is tested here.
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Publisher</title><link>https://publisher.example.test/</link><description>Fixture</description>
            <item><title>Same title</title><guid isPermaLink="false">GUID</guid>
              <enclosure url="https://audio.example.test/shared.mp3?a=1&amp;b=2" type="audio/mpeg" length="100"/>
            </item>
            <item><title>Same title</title><guid isPermaLink="false">OTHER</guid>
              <enclosure url="https://audio.example.test/shared.mp3?a=1&amp;b=2" type="audio/mpeg" length="100"/>
            </item>
            <item><title>No GUID</title>
              <enclosure url="https://audio.example.test/different.mp3" type="audio/mpeg" length="100"/>
            </item>
          </channel>
        </rss>
        """
        let feed = card.canonicalFeed
        let parsed = try FeedParser.parse(data: Data(rss.utf8), podcastID: UUID(), feedURL: feed)
        try #require(parsed.episodes.count == 3)
        #expect(parsed.episodes[0].id == parsed.episodes[1].id)
        #expect(parsed.guids[parsed.episodes[0].id] == "OTHER")
        #expect(parsed.publisherItemGUIDs == ["GUID", "OTHER", nil])
        #expect(parsed.episodes[0].audioURL?.absoluteString == card.enclosure.absoluteString)
        #expect(DiscoverEditorialIdentity.matches(card, source: feed, parsed: parsed))
    }

    private func episode(
        guid: String = "GUID", feed: String = "https://PUBLISHER.example.test/feed/", editorialRank: Int = 1
    ) -> [String: Any] {
        [
            "canonicalFeed": feed,
            "publisherGUID": guid,
            "publisherEpisodeReference": "test-episode-record",
            "title": "Episode \(guid)",
            "show": "Synthetic test publisher",
            "host": "Synthetic test host",
            "sourceURL": "https://publisher.example.test/episode",
            "licenseTitle": "CC BY-SA 4.0",
            "licenseURL": "https://creativecommons.org/licenses/by-sa/4.0/",
            "mediaUnaltered": true,
            "kind": "full",
            "kindEvidence": "test-publisher-kind",
            "language": "en",
            "languageEvidence": "test-publisher-language",
            "publishedAt": "2027-01-10T00:00:00Z",
            "dateEvidence": "test-publisher-date",
            "enclosure": "https://audio.example.test/\(guid).mp3",
            "mediaStatus": "verifiedPlayable",
            "mediaVerifiedAt": "2027-01-12T00:00:00Z",
            "mediaVerificationReference": "test-media-receipt",
            "rightsReference": "test-rights-receipt",
            "topicEvidence": ["science": 3],
            "editorialRank": editorialRank
        ]
    }

    private func snapshot(
        decision: String = "approved",
        scope: String = "editorial",
        validUntil: String = "2027-02-01T00:00:00Z",
        episodes: [[String: Any]]
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "decision": decision, "scope": scope, "approvalReference": "test-approval",
            "approvedAt": "2027-01-13T00:00:00Z", "validUntil": validUntil, "episodes": episodes
        ])
    }
}
