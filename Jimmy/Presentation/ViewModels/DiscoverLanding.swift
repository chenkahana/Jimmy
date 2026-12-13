import Foundation
import JimmyKit

/// What Discover's landing page shows, worked out from Apple's top shows chart and the shows the listener
/// follows. Everything here comes from the chart: no invented picks, and no personal reason unless a followed
/// show in the chart supports it.
nonisolated struct DiscoverLanding {
    /// A chart show with its rank in the whole chart, which a topic filter never renumbers.
    struct RankedShow: Identifiable, Hashable {
        let rank: Int
        let show: PodcastSearchResult
        var id: Int { show.id }

        static func == (lhs: RankedShow, rhs: RankedShow) -> Bool { lhs.rank == rhs.rank && lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    enum ShelfKind: Hashable {
        /// Unfollowed chart shows in the same topic as a followed one.
        case becauseYouFollow(showTitle: String, topic: String)
        /// The highest-ranked unfollowed show in each topic.
        case topOfEachTopic
    }

    struct Shelf: Identifiable {
        let kind: ShelfKind
        let shows: [RankedShow]
        var id: ShelfKind { kind }
    }

    static let featureLimit = 3
    static let shelfLimit = 10
    /// A shelf with fewer shows than this reads as a gap, not a collection.
    static let minimumShelfCount = 3

    /// The top-ranked shows the listener doesn't follow yet, for the hero.
    let featured: [RankedShow]
    let shelves: [Shelf]
    /// Topics present in the chart, ordered by their best-ranked show.
    let topics: [String]
    let ranked: [RankedShow]

    /// `pinnedFeatureIDs` keeps the hero's shows for the visit: following one from the hero must not make
    /// its page vanish under the listener's finger. They're used only while every one is still in the chart.
    /// `chartRanks` gives each show its rank in the chart it came from, so a partly loaded chart or a failed
    /// lookup never renumbers the rest; without it a show's position is its rank.
    init(
        charts: [PodcastSearchResult], chartRanks: [Int: Int] = [:], followedFeedKeys: Set<String>,
        pinnedFeatureIDs: [Int]? = nil
    ) {
        let ranked = charts.enumerated().map {
            RankedShow(rank: chartRanks[$0.element.id] ?? $0.offset + 1, show: $0.element)
        }
        let isFollowed = { (entry: RankedShow) in
            followedFeedKeys.contains(FeedURLNormalizer.key(for: entry.show.feedURL))
        }
        let unfollowed = ranked.filter { !isFollowed($0) }

        self.ranked = ranked
        let byID = Dictionary(ranked.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let pinned = pinnedFeatureIDs?.compactMap({ byID[$0] }), !pinned.isEmpty,
           pinned.count == pinnedFeatureIDs?.count {
            featured = pinned
        } else {
            featured = Array(unfollowed.prefix(Self.featureLimit))
        }
        var topics: [String] = []
        for entry in ranked where !entry.show.genre.isEmpty && !topics.contains(entry.show.genre) {
            topics.append(entry.show.genre)
        }
        self.topics = topics

        var used = Set(featured.map(\.id))
        var shelves: [Shelf] = []

        // The best-ranked followed show whose topic still has enough unfollowed shows to fill a shelf.
        for followed in ranked where isFollowed(followed) && !followed.show.genre.isEmpty {
            let picks = unfollowed.filter { $0.show.genre == followed.show.genre && !used.contains($0.id) }
            guard picks.count >= Self.minimumShelfCount else { continue }
            let shelf = Array(picks.prefix(Self.shelfLimit))
            shelves.append(Shelf(kind: .becauseYouFollow(showTitle: followed.show.title, topic: followed.show.genre),
                                 shows: shelf))
            used.formUnion(shelf.map(\.id))
            break
        }

        var topicPicks: [RankedShow] = []
        for topic in topics {
            if let pick = unfollowed.first(where: { $0.show.genre == topic && !used.contains($0.id) }) {
                topicPicks.append(pick)
            }
        }
        if topicPicks.count >= Self.minimumShelfCount {
            shelves.append(Shelf(kind: .topOfEachTopic, shows: Array(topicPicks.prefix(Self.shelfLimit))))
        }
        self.shelves = shelves
    }

    /// The chart, or one topic of it, keeping each show's rank in the whole chart.
    func chart(topic: String?) -> [RankedShow] {
        guard let topic else { return ranked }
        return ranked.filter { $0.show.genre == topic }
    }
}
