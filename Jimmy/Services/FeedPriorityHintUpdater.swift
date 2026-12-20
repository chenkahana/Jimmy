import Foundation
import FoundationModels
import JimmyKit

@Generable
struct FeedPriorityModelHints {
    var preferredSlots: [Int]
}

/// Foreground-only maintenance. There is deliberately no dependency from `refreshAll()` to
/// this service: refresh reads a previous completed snapshot from SQLite or runs without one.
@MainActor
final class FeedPriorityHintUpdater {
    private var updating = false
    private var nextCheck: Date?

    func updateIfDue(store: Store) async {
        await updateIfDue(now: Date(), load: { try await store.feedPrioritySnapshot() },
                          save: { try await store.saveFeedPriorityHintCache($0) },
                          isAvailable: { SystemLanguageModel.default.isAvailable },
                          infer: { prompt in
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                    Compare coarse podcast listening signals. Prefer sustained recent interest over a
                    one-off play or queue entry. Only return slot numbers from the input for which
                    you have positive evidence of interest. If uncertain, return no slots.
                    """
            )
            let response = try await session.respond(to: prompt, generating: FeedPriorityModelHints.self)
            return response.content.preferredSlots
        })
    }

    /// Injectable for rate-limit/unavailable/cancellation tests with no Apple Intelligence access.
    func updateIfDue(
        now: Date,
        load: () async throws -> Store.FeedPrioritySnapshot,
        save: (FeedPriorityHintCache?) async throws -> Void,
        isAvailable: () -> Bool,
        infer: (String) async throws -> [Int]
    ) async {
        guard !updating, !Task.isCancelled, nextCheck.map({ now >= $0 }) ?? true else { return }
        updating = true
        defer { updating = false }
        do {
            let snapshot = try await load()
            try Task.checkCancellation()
            // If support is disabled or temporarily unavailable, deterministic ranking still works.
            guard isAvailable() else {
                if snapshot.hintCache != nil { try await save(nil) }
                nextCheck = now.addingTimeInterval(60 * 60)
                return
            }
            if let cached = snapshot.hintCache, !cached.isDue(now: now) { return }

            // No titles, IDs, descriptions, raw playback rows, or model tools in this prompt.
            // Cases with only a single strong candidate don't benefit from a tie-breaker.
            let active = snapshot.evidence.filter { $0.value.affinity > 0 }
            let ties = Dictionary(grouping: active.keys, by: { active[$0]?.affinity ?? 0 })
            let candidates = ties.filter { $0.value.count > 1 }.keys.sorted(by: >).flatMap { score in
                ties[score, default: []].sorted { $0.uuidString < $1.uuidString }
            }.prefix(20)
            let slots = candidates.compactMap { id in active[id].map { (id, $0) } }
            guard slots.count > 1 else {
                nextCheck = now.addingTimeInterval(6 * 60 * 60)
                return
            }
            let prompt = slots.enumerated().map { slot, item -> String in
                let (_, facts) = item
                return "Slot \(slot): recent time band \(facts.recentListeningBand) of 6; active days band \(facts.activeDaysBand) of 6; queued band \(facts.queuedEpisodes) of 2"
            }.joined(separator: "\n")
            nextCheck = now.addingTimeInterval(6 * 60 * 60)
            let chosen = try await infer(prompt)
            try Task.checkCancellation()
            guard chosen.count <= slots.count, Set(chosen).count == chosen.count,
                  chosen.allSatisfy({ slots.indices.contains($0) }) else { return }
            let hints = Dictionary<UUID, FeedRefreshEvidence>(uniqueKeysWithValues: chosen.map { slots[$0] })
            try await save(FeedPriorityHintCache(generatedAt: now, evidence: hints))
        } catch is CancellationError {
            // A scene transition cancels inference and never commits its unfinished result.
        } catch {
            // Don't log prompts, inferred preferences, or model errors that might include data.
            nextCheck = now.addingTimeInterval(6 * 60 * 60)
        }
    }
}
