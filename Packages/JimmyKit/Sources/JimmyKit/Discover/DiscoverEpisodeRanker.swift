import Foundation

/// Ranks an already available public catalog. Neither candidates nor taste cross a network
/// boundary here. The manifest producer is responsible for verifying enclosure availability,
/// identifying rebroadcasts and supplying stable feed/episode IDs and reviewed topic evidence.
public nonisolated enum DiscoverEpisodeRanker {
    public enum Language: String, Hashable, Sendable {
        case english = "en"
        case hebrew = "he"
    }

    public enum EpisodeKind: Hashable, Sendable {
        case full, trailer, promotion, replay, unknown
    }

    public enum TopicEvidence: Int, Hashable, Sendable {
        case description = 1
        case titleOrChapter = 3
    }

    public struct EpisodeID: Hashable, Sendable {
        public let feed: String
        public let guid: String

        public init(feed: String, guid: String) {
            self.feed = feed
            self.guid = guid
        }
    }

    public struct Candidate: Equatable, Sendable {
        public let id: EpisodeID
        public let enclosure: URL
        public let language: Language
        public let kind: EpisodeKind
        public let publishedAt: Date
        public let duration: TimeInterval?
        /// Positive evidence from the catalog producer, not an HTTP request from this ranker.
        public let mediaVerified: Bool
        public let topics: [String: TopicEvidence]
        /// Smaller is better. Nil means no editorial endorsement or chart position, respectively.
        public let editorialRank: Int?
        public let popularRank: Int?

        public init(
            id: EpisodeID, enclosure: URL, language: Language, kind: EpisodeKind,
            publishedAt: Date, duration: TimeInterval?, mediaVerified: Bool,
            topics: [String: TopicEvidence] = [:], editorialRank: Int? = nil, popularRank: Int? = nil
        ) {
            self.id = id
            self.enclosure = enclosure
            self.language = language
            self.kind = kind
            self.publishedAt = publishedAt
            self.duration = duration
            self.mediaVerified = mediaVerified
            self.topics = topics
            self.editorialRank = editorialRank
            self.popularRank = popularRank
        }
    }

    public struct Taste: Equatable, Sendable {
        /// These IDs come from the app's shared topic taxonomy, not raw catalog text.
        public let selectedTopics: Set<String>
        /// Only explicit, locally observed listening contributes. Do not derive these IDs from
        /// imported or manually marked played flags. Such flags belong in `Exclusions`.
        public let observedListeningTopics: Set<String>

        public init(selectedTopics: Set<String> = [], observedListeningTopics: Set<String> = []) {
            self.selectedTopics = selectedTopics
            self.observedListeningTopics = observedListeningTopics
        }
    }

    public struct Exclusions: Sendable {
        public let played: Set<EpisodeID>
        public let queued: Set<EpisodeID>
        /// Include known aliases for played and queued episodes when they are available.
        public let enclosures: Set<URL>

        public init(played: Set<EpisodeID> = [], queued: Set<EpisodeID> = [], enclosures: Set<URL> = []) {
            self.played = played
            self.queued = queued
            self.enclosures = enclosures
        }
    }

    public enum Shelf: Equatable, Sendable {
        case forYou, editorial, popular
    }

    public enum Reason: Equatable, Sendable {
        case selectedTopic(String)
        case observedListeningTopic(String)
        case editorial
        case popular
    }

    public struct Pick: Equatable, Sendable {
        public let candidate: Candidate
        public let reason: Reason
    }

    /// A description-only mention never earns a personalized recommendation. If the evidence is
    /// sparse, return fewer picks instead of using popular content under a personalized label.
    /// Metadata freshness is intentionally conservative for these shelves; archive browsing, if
    /// added, should be explicit and separately ranked. No automatic editorial-to-chart fallback.
    public static func rank(
        _ catalog: [Candidate], shelf: Shelf, language: Language, now: Date,
        taste: Taste = Taste(), excluding exclusions: Exclusions = Exclusions(),
        maximumDuration: TimeInterval? = nil, freshness: TimeInterval = 45 * 86_400,
        limit: Int = 3
    ) -> [Pick] {
        guard limit > 0, freshness.isFinite, freshness >= 0 else { return [] }
        if let maximumDuration, !maximumDuration.isFinite || maximumDuration <= 0 { return [] }
        let eligible: [(readiness: Int, secondary: Int, pick: Pick)] = catalog.compactMap { candidate in
            let age = now.timeIntervalSince(candidate.publishedAt)
            guard candidate.language == language, candidate.kind == .full, candidate.mediaVerified,
                  candidate.enclosure.scheme?.lowercased() == "https", candidate.enclosure.host != nil,
                  !candidate.id.feed.isEmpty, !candidate.id.guid.isEmpty,
                  age >= 0, age <= freshness, !exclusions.played.contains(candidate.id),
                  !exclusions.queued.contains(candidate.id), !exclusions.enclosures.contains(candidate.enclosure)
            else { return nil }
            if let duration = candidate.duration, !duration.isFinite || duration <= 0 { return nil }
            if let maximumDuration, !(candidate.duration.map { $0 <= maximumDuration } ?? false) { return nil }
            switch shelf {
            case .forYou:
                let strong = Set(candidate.topics.compactMap { $0.value == .titleOrChapter ? $0.key : nil })
                let selected = strong.intersection(taste.selectedTopics)
                let observed = strong.intersection(taste.observedListeningTopics).subtracting(selected)
                let reason: Reason
                if let topic = selected.min() {
                    reason = .selectedTopic(topic)
                } else if let topic = observed.min() {
                    reason = .observedListeningTopic(topic)
                } else {
                    return nil
                }
                return (selected.isEmpty ? 1 : 0, -(selected.count + observed.count), Pick(candidate: candidate, reason: reason))
            case .editorial:
                guard let rank = candidate.editorialRank, rank > 0 else { return nil }
                return (rank, 0, Pick(candidate: candidate, reason: .editorial))
            case .popular:
                guard let rank = candidate.popularRank, rank > 0 else { return nil }
                return (rank, 0, Pick(candidate: candidate, reason: .popular))
            }
        }
        let ordered = eligible.sorted { lhs, rhs in
            if lhs.readiness != rhs.readiness { return lhs.readiness < rhs.readiness }
            if lhs.secondary != rhs.secondary { return lhs.secondary < rhs.secondary }
            let l = lhs.pick.candidate, r = rhs.pick.candidate
            if l.publishedAt != r.publishedAt { return l.publishedAt > r.publishedAt }
            if l.id.feed != r.id.feed { return l.id.feed < r.id.feed }
            if l.id.guid != r.id.guid { return l.id.guid < r.id.guid }
            return l.enclosure.absoluteString < r.enclosure.absoluteString
        }
        var seenFeeds: Set<String> = []
        var seenEnclosures: Set<URL> = []
        var picks: [Pick] = []
        for row in ordered {
            let candidate = row.pick.candidate
            guard !seenFeeds.contains(candidate.id.feed), !seenEnclosures.contains(candidate.enclosure) else { continue }
            seenFeeds.insert(candidate.id.feed)
            seenEnclosures.insert(candidate.enclosure)
            picks.append(row.pick)
            if picks.count == limit { break }
        }
        return picks
    }
}
