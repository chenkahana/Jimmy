import Foundation

/// Fetch priority is independent of Library display and the playback Queue.
public nonisolated struct FeedRefreshEvidence: Codable, Equatable, Sendable {
    public let queuedEpisodes: Int
    public let recentListeningBand: Int
    public let activeDaysBand: Int

    public init(queuedEpisodes: Int = 0, recentListeningSeconds: Double = 0, activeDays: Int = 0) {
        self.queuedEpisodes = min(max(queuedEpisodes, 0), 2)
        let boundedSeconds = recentListeningSeconds.isFinite ? min(max(recentListeningSeconds, 0), 3_600) : 0
        recentListeningBand = Int(boundedSeconds) / 600
        activeDaysBand = min(max(activeDays, 0), 6)
    }

    public var affinity: Int { 4 * (queuedEpisodes + recentListeningBand + activeDaysBand) }
}

public nonisolated struct FeedRefreshCandidate: Sendable {
    public let id: UUID
    public let lastAttempt: Date?
    public let isPlaying: Bool
    public let autoAddsToQueue: Bool
    public let evidence: FeedRefreshEvidence

    public init(id: UUID, lastAttempt: Date? = nil, isPlaying: Bool = false,
                autoAddsToQueue: Bool = false, evidence: FeedRefreshEvidence = .init()) {
        self.id = id
        self.lastAttempt = lastAttempt
        self.isPlaying = isPlaying
        self.autoAddsToQueue = autoAddsToQueue
        self.evidence = evidence
    }

    private var interestTier: Int { isPlaying ? 2 : (autoAddsToQueue ? 1 : 0) }

    /// One snapshot for all of a pass's workers. Even a pass cut down to its first dispatch
    /// batch advances coverage: slots 1, 4, 7, etc. favor the least recently attempted shows.
    public static func order(_ candidates: [Self], hintedIDs: Set<UUID> = []) -> [UUID] {
        var seen = Set<UUID>()
        let unique = candidates.filter { seen.insert($0.id).inserted }
        let coverage = unique.sorted(by: older)
        let affinity = unique.sorted { lhs, rhs in
            if lhs.interestTier != rhs.interestTier { return lhs.interestTier > rhs.interestTier }
            func score(_ item: Self) -> Int {
                let base = item.evidence.affinity
                return base + (base > 0 && hintedIDs.contains(item.id) ? 1 : 0)
            }
            let l = score(lhs), r = score(rhs)
            if l != r { return l > r }
            return older(lhs, rhs)
        }
        var coverageIndex = 0
        var affinityIndex = 0
        seen.removeAll(keepingCapacity: true)
        var ids = [UUID]()
        ids.reserveCapacity(unique.count)
        for slot in unique.indices {
            if slot % 3 == 0 {
                while seen.contains(coverage[coverageIndex].id) { coverageIndex += 1 }
                ids.append(coverage[coverageIndex].id)
            } else {
                while seen.contains(affinity[affinityIndex].id) { affinityIndex += 1 }
                ids.append(affinity[affinityIndex].id)
            }
            seen.insert(ids[slot])
        }
        return ids
    }

    private static func older(_ lhs: Self, _ rhs: Self) -> Bool {
        let l = lhs.lastAttempt ?? .distantPast, r = rhs.lastAttempt ?? .distantPast
        return l == r ? lhs.id.uuidString < rhs.id.uuidString : l < r
    }
}

/// A periodic model result, not listener history. Each hint is tied to the same coarse
/// evidence at use time so stale outputs cannot affect feeds whose signal bands changed.
public nonisolated struct FeedPriorityHintCache: Codable, Equatable, Sendable {
    public static let updateInterval: TimeInterval = 3 * 24 * 60 * 60
    public static let expiration: TimeInterval = 7 * 24 * 60 * 60
    public let generatedAt: Date
    public let evidence: [UUID: FeedRefreshEvidence]

    public init(generatedAt: Date, evidence: [UUID: FeedRefreshEvidence]) {
        self.generatedAt = generatedAt
        self.evidence = evidence
    }

    public func isDue(now: Date) -> Bool {
        let age = now.timeIntervalSince(generatedAt)
        return age < 0 || age >= Self.updateInterval
    }

    public func hints(matching current: [UUID: FeedRefreshEvidence], now: Date = Date()) -> Set<UUID> {
        let age = now.timeIntervalSince(generatedAt)
        guard age >= 0, age < Self.expiration else { return [] }
        return Set(evidence.compactMap { id, facts in
            facts.affinity > 0 && current[id] == facts ? id : nil
        })
    }
}
