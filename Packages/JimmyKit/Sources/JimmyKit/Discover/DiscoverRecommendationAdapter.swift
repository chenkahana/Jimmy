import Foundation

/// One local contract for every Discover recommendation shelf. Production reads only the
/// reviewed, app-bundled snapshot; it never turns directory results or listening into requests.
public nonisolated enum DiscoverRecommendationAdapter {
    public typealias Ranker = DiscoverEpisodeRanker
    public static let pilotTopic = "tts-open-source-licensing"

    public enum Scope: String, Sendable {
        case editorial, englishTopicPilot
    }

    public enum HiddenReason: Equatable, Sendable {
        case offline, noApprovedSnapshot, noEligibleEpisodes, notOptedIn, playbackUnverified
    }

    public enum Shelf: Equatable, Sendable {
        case forYou, editorial, topicPilot
    }

    public struct Card: Equatable, Identifiable, Sendable {
        public let id: Ranker.EpisodeID
        public let title: String
        public let show: String
        public let host: String
        public let sourceURL: URL
        public let licenseTitle: String
        public let licenseURL: URL
        public let reason: Ranker.Reason
    }

    public struct Section: Equatable, Sendable {
        public let shelf: Shelf
        public let cards: [Card]
    }

    public enum Presentation: Equatable, Sendable {
        case hidden(HiddenReason)
        case visible(Section)

        /// The app inserts a shelf only when this projection is present.
        public var section: Section? {
            if case .visible(let section) = self { return section }
            return nil
        }
    }

    /// Approval is local release provenance, not a decision inferred from RSS or chart metadata.
    /// The producer signs off on one versioned bundle resource; entries also require their own
    /// rights and media receipts. Arbitrary network or writable cache data is not a source.
    public static func present(
        approvedSnapshotData data: Data?,
        isOnline: Bool,
        language: Ranker.Language,
        now: Date,
        playbackVerified: Bool,
        requiredScope: Scope? = nil,
        pilotOptIn: Bool = false,
        taste: Ranker.Taste = .init(),
        excluding: Ranker.Exclusions = .init()
    ) -> Presentation {
        guard isOnline else { return .hidden(.offline) }
        guard let data, data.count <= 256 * 1024 else { return .hidden(.noApprovedSnapshot) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(ApprovedSnapshot.self, from: data),
              snapshot.schemaVersion == 1, snapshot.decision == "approved",
              !snapshot.approvalReference.isBlank,
              snapshot.approvedAt <= now, snapshot.validUntil > now
        else { return .hidden(.noApprovedSnapshot) }

        guard let scope = Scope(rawValue: snapshot.scope), requiredScope == nil || scope == requiredScope
        else { return .hidden(.noApprovedSnapshot) }
        let isPilot = scope == .englishTopicPilot
        if isPilot {
            guard language == .english, snapshot.episodes.count <= 1 else { return .hidden(.noEligibleEpisodes) }
            guard pilotOptIn else { return .hidden(.notOptedIn) }
        }
        guard playbackVerified else { return .hidden(.playbackUnverified) }
        let entries = snapshot.episodes.compactMap { row -> ApprovedSnapshotEpisode.Adapted? in
            if isPilot {
                guard row.topicEvidence?[pilotTopic] == Ranker.TopicEvidence.titleOrChapter.rawValue,
                      row.licenseURL.absoluteString == "https://creativecommons.org/licenses/by-sa/4.0/",
                      row.mediaUnaltered
                else { return nil }
            }
            return row.adapted(asOf: now, latestVerification: snapshot.approvedAt)
        }
        let byID = Dictionary(grouping: entries, by: { $0.candidate.id })
        // A conflicting duplicate can't supply a trustworthy title, enclosure or reason.
        let unique = byID.compactMapValues { $0.count == 1 ? $0[0] : nil }
        let candidates = unique.values.map(\.candidate)

        let shelves: [(Ranker.Shelf, Shelf)] = isPilot ? [(.forYou, .topicPilot)] : [(.forYou, .forYou), (.editorial, .editorial)]
        let rankingTaste = isPilot ? Ranker.Taste(selectedTopics: [pilotTopic]) : taste
        for (rankShelf, displayShelf) in shelves {
            let picks = Ranker.rank(candidates, shelf: rankShelf, language: language, now: now,
                                    taste: rankingTaste, excluding: excluding)
            let cards = picks.compactMap { pick -> Card? in
                guard let entry = unique[pick.candidate.id] else { return nil }
                return Card(id: pick.candidate.id, title: entry.title, show: entry.show,
                            host: entry.host, sourceURL: entry.sourceURL, licenseTitle: entry.licenseTitle,
                            licenseURL: entry.licenseURL, reason: pick.reason)
            }
            if !cards.isEmpty { return .visible(Section(shelf: displayShelf, cards: cards)) }
        }
        return .hidden(.noEligibleEpisodes)
    }
}

private nonisolated struct ApprovedSnapshot: Decodable {
    let schemaVersion: Int
    let decision: String
    let scope: String
    let approvalReference: String
    let approvedAt: Date
    let validUntil: Date
    let episodes: [ApprovedSnapshotEpisode]
}

private nonisolated struct ApprovedSnapshotEpisode: Decodable {
    typealias Ranker = DiscoverEpisodeRanker

    let canonicalFeed: URL
    let publisherGUID: String
    let publisherEpisodeReference: String
    let title: String
    let show: String
    let host: String
    let sourceURL: URL
    let licenseTitle: String
    let licenseURL: URL
    let mediaUnaltered: Bool
    let kind: String
    let kindEvidence: String
    let language: String
    let languageEvidence: String
    let publishedAt: Date
    let dateEvidence: String
    let duration: TimeInterval?
    let enclosure: URL
    let mediaStatus: String
    let mediaVerifiedAt: Date
    let mediaVerificationReference: String
    let rightsReference: String
    let topicEvidence: [String: Int]?
    let editorialRank: Int?

    struct Adapted {
        let candidate: Ranker.Candidate
        let title: String
        let show: String
        let host: String
        let sourceURL: URL
        let licenseTitle: String
        let licenseURL: URL
    }

    func adapted(asOf now: Date, latestVerification: Date) -> Adapted? {
        guard let feed = strictHTTPS(canonicalFeed), let audio = strictHTTPS(enclosure),
              feed.fragment == nil, audio.fragment == nil,
              strictHTTPS(sourceURL) != nil, strictHTTPS(licenseURL) != nil,
              !host.isBlank, !licenseTitle.isBlank,
              !publisherGUID.isBlank, publisherGUID == publisherGUID.trimmingCharacters(in: .whitespacesAndNewlines),
              !publisherEpisodeReference.isBlank,
              !title.isBlank, !show.isBlank, kind == "full", !kindEvidence.isBlank,
              let language = Ranker.Language(rawValue: self.language), !languageEvidence.isBlank,
              publishedAt <= now, !dateEvidence.isBlank,
              mediaStatus == "verifiedPlayable", mediaVerifiedAt >= publishedAt,
              mediaVerifiedAt <= latestVerification, !mediaVerificationReference.isBlank,
              !rightsReference.isBlank
        else { return nil }

        // Keep the publisher GUID case-sensitive and opaque. This pair is never a Store ID.
        let feedKey = FeedURLNormalizer.key(for: canonicalFeed)
        let topics = (topicEvidence ?? [:]).compactMapValues(Ranker.TopicEvidence.init(rawValue:))
        return Adapted(candidate: Ranker.Candidate(
            id: .init(feed: feedKey, guid: publisherGUID), enclosure: enclosure,
            language: language, kind: .full, publishedAt: publishedAt, duration: duration,
            mediaVerified: true, topics: topics, editorialRank: editorialRank
        ), title: title, show: show, host: host, sourceURL: sourceURL, licenseTitle: licenseTitle, licenseURL: licenseURL)
    }

    private func strictHTTPS(_ url: URL) -> URLComponents? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil
        else { return nil }
        return parts
    }
}

private extension String {
    nonisolated var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
