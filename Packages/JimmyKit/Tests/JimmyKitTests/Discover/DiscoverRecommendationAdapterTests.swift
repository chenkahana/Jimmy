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
