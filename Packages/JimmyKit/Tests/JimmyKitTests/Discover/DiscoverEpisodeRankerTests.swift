import Foundation
import Testing
@testable import JimmyKit

struct DiscoverEpisodeRankerTests {
    typealias Ranker = DiscoverEpisodeRanker
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func episode(
        _ id: String, feed: String? = nil, enclosure: String? = nil,
        language: Ranker.Language = .english, kind: Ranker.EpisodeKind = .full,
        daysAgo: TimeInterval = 1, duration: TimeInterval? = 600, verified: Bool = true,
        topics: [String: Ranker.TopicEvidence] = [:], editorial: Int? = nil, popular: Int? = nil
    ) -> Ranker.Candidate {
        .init(
            id: .init(feed: feed ?? id, guid: id),
            enclosure: URL(string: enclosure ?? "https://example.test/\(id).mp3")!,
            language: language, kind: kind, publishedAt: now.addingTimeInterval(-daysAgo * 86_400),
            duration: duration, mediaVerified: verified, topics: topics, editorialRank: editorial, popularRank: popular
        )
    }

    @Test func coldStartHasNoPersonalizedShelfAndDoesNotRelabelCharts() {
        let feature = episode("editor", editorial: 3)
        let chart = episode("chart", popular: 1)
        #expect(Ranker.rank([feature, chart], shelf: .forYou, language: .english, now: now).isEmpty)
        #expect(Ranker.rank([feature, chart], shelf: .editorial, language: .english, now: now).map(\.reason) == [.editorial])
        #expect(Ranker.rank([feature, chart], shelf: .popular, language: .english, now: now).map(\.reason) == [.popular])
        #expect(Ranker.rank([chart], shelf: .editorial, language: .english, now: now).isEmpty)
    }

    @Test func importedPlayedIDsCanExcludeButCannotProvideTaste() {
        let marked = episode("marked", topics: ["finance": .titleOrChapter], editorial: 1)
        let other = episode("other", topics: ["finance": .titleOrChapter], editorial: 2)
        let exclusions = Ranker.Exclusions(played: [marked.id])
        #expect(Ranker.rank([marked, other], shelf: .forYou, language: .english, now: now, excluding: exclusions).isEmpty)
        let editorial = Ranker.rank([marked, other], shelf: .editorial, language: .english, now: now, excluding: exclusions)
        #expect(editorial.map(\.candidate.id) == [other.id])
        #expect(editorial.map(\.reason) == [.editorial])
    }

    @Test func selectedAndObservedReasonsAreDifferentAndDeterministic() {
        let observed = episode("observed", topics: ["storage": .titleOrChapter])
        let selected = episode("selected", daysAgo: 3, topics: ["chips": .titleOrChapter, "hardware": .titleOrChapter])
        let passingMention = episode("weak", topics: ["storage": .description])
        let taste = Ranker.Taste(selectedTopics: ["hardware", "chips"], observedListeningTopics: ["storage", "chips"])
        let picks = Ranker.rank([observed, passingMention, selected], shelf: .forYou, language: .english, now: now, taste: taste)
        #expect(picks.map(\.candidate.id) == [selected.id, observed.id])
        #expect(picks.map(\.reason) == [.selectedTopic("chips"), .observedListeningTopic("storage")])
    }

    @Test func filtersLocalizedAndExplicitDurationRequestsWithoutInventingUnknownTime() {
        let list = [episode("en", editorial: 1), episode("he-long", language: .hebrew, duration: 1_201, editorial: 1),
                    episode("he-short", language: .hebrew, duration: 1_200, editorial: 2),
                    episode("he-unknown", language: .hebrew, duration: nil, editorial: 3)]
        let picks = Ranker.rank(list, shelf: .editorial, language: .hebrew, now: now, maximumDuration: 1_200)
        #expect(picks.map(\.candidate.id.guid) == ["he-short"])
        #expect(Ranker.rank(list, shelf: .editorial, language: .hebrew, now: now).count == 3)
    }

    @Test func rejectsUnsupportedMediaAndMisleadingFreshness() {
        let list = [episode("trailer", kind: .trailer, editorial: 1), episode("promo", kind: .promotion, editorial: 1),
                    episode("rerun", kind: .replay, editorial: 1), episode("unknown", kind: .unknown, editorial: 1),
                    episode("unverified", verified: false, editorial: 1), episode("badurl", enclosure: "http://example.test/x", editorial: 1),
                    episode("stale", daysAgo: 46, editorial: 1), episode("future", daysAgo: -1, editorial: 1),
                    episode("negative", duration: -5, editorial: 1), episode("nonfinite", duration: .nan, editorial: 1),
                    episode("ok", daysAgo: 45, editorial: 1)]
        #expect(Ranker.rank(list, shelf: .editorial, language: .english, now: now).map(\.candidate.id.guid) == ["ok"])
    }

    @Test func diverseShelfAndQueueAliasesBlockDuplicates() {
        let first = episode("a", feed: "f", editorial: 1)
        let sameShow = episode("b", feed: "f", editorial: 2)
        let audioAlias = episode("alias", enclosure: first.enclosure.absoluteString, editorial: 2)
        let queued = episode("queued", editorial: 2)
        let queuedAlias = episode("queued-alias", enclosure: queued.enclosure.absoluteString, editorial: 2)
        let second = episode("second", editorial: 3)
        let candidates = [audioAlias, queued, first, queuedAlias, second, sameShow, first]
        let exclusions = Ranker.Exclusions(queued: [queued.id], enclosures: [queued.enclosure])
        let output = Ranker.rank(candidates, shelf: .editorial, language: .english, now: now, excluding: exclusions)
        #expect(output.map(\.candidate.id) == [first.id, second.id])
        #expect(Ranker.rank(candidates, shelf: .editorial, language: .english, now: now, limit: 0).isEmpty)
    }

    @Test func tiedResultsAreIndependentOfCatalogOrder() {
        let first = episode("a", editorial: 1)
        let second = episode("b", editorial: 1)
        func rank(_ rows: [Ranker.Candidate]) -> [Ranker.Pick] {
            Ranker.rank(rows, shelf: .editorial, language: .english, now: now)
        }
        #expect(rank([second, first]) == rank([first, second]))
    }
}
