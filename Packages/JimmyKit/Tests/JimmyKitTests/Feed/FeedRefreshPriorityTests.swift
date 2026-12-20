import Foundation
import Testing
@testable import JimmyKit

struct FeedRefreshPriorityTests {
    private func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
    }

    @Test func storesFourAffinityAndTwoCoverageSlotsInFirstSix() {
        let handled = Date(timeIntervalSince1970: 1_000)
        let favorites = (10..<18).map { FeedRefreshCandidate(id: id($0), lastAttempt: handled,
                                                             evidence: .init(recentListeningSeconds: 3_600)) }
        let quiet = (0..<9).map { FeedRefreshCandidate(id: id($0)) }
        let order = FeedRefreshCandidate.order(favorites + quiet)
        #expect(Array(order.prefix(6)) == [id(0), id(10), id(11), id(1), id(12), id(13)])
        #expect(Set(order) == Set((favorites + quiet).map(\.id)))
        #expect(FeedRefreshCandidate.order(Array((favorites + quiet).reversed())) == order)
    }

    @Test func aTruncatedPassKeepsAdvancingCoverageDespiteStableFavorites() {
        var seen = Set<UUID>()
        var attempts: [UUID: Date] = [:]
        for tick in 1...75 {
            let candidates = (0..<75).map {
                FeedRefreshCandidate(id: id($0), lastAttempt: attempts[id($0)], autoAddsToQueue: $0 < 6)
            }
            guard let first = FeedRefreshCandidate.order(candidates).first else { continue }
            seen.insert(first)
            attempts[first] = Date(timeIntervalSince1970: Double(tick))
        }
        #expect(seen.count == 75)
    }

    @Test func aiChangesTiesButNotExplicitIntentOrStrongerSignals() {
        let older = FeedRefreshCandidate(id: id(0))
        let date = Date(timeIntervalSince1970: 1_000)
        let a = FeedRefreshCandidate(id: id(1), lastAttempt: date, evidence: .init(queuedEpisodes: 1))
        let b = FeedRefreshCandidate(id: id(2), lastAttempt: date, evidence: .init(recentListeningSeconds: 600))
        #expect(FeedRefreshCandidate.order([older, a, b]) == [older.id, a.id, b.id])
        #expect(FeedRefreshCandidate.order([older, a, b], hintedIDs: [b.id]) == [older.id, b.id, a.id])
        let explicit = FeedRefreshCandidate(id: a.id, lastAttempt: date, autoAddsToQueue: true)
        #expect(FeedRefreshCandidate.order([older, explicit, b], hintedIDs: [b.id]) == [older.id, a.id, b.id])
    }

    @Test func absentOrChangedEvidenceAndExpiredHintsFallBack() {
        let then = Date(timeIntervalSince1970: 1_000)
        let facts = FeedRefreshEvidence(queuedEpisodes: 1)
        let cache = FeedPriorityHintCache(generatedAt: then, evidence: [id(1): facts, id(2): .init()])
        #expect(cache.hints(matching: [id(1): facts, id(2): .init()], now: then) == [id(1)])
        #expect(cache.hints(matching: [id(1): .init(queuedEpisodes: 2)], now: then).isEmpty)
        #expect(cache.hints(matching: [id(1): facts], now: then.addingTimeInterval(FeedPriorityHintCache.expiration)).isEmpty)
        #expect(!cache.isDue(now: then.addingTimeInterval(FeedPriorityHintCache.updateInterval - 1)))
        #expect(cache.isDue(now: then.addingTimeInterval(FeedPriorityHintCache.updateInterval)))
    }
}
