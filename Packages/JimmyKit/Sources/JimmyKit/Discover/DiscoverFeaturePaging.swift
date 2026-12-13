import Foundation

/// Paging state for Discover's featured-episode hero (CK-267). Pure and nonisolated so the
/// single/multiple/empty, refresh and cap rules are unit-testable without rendering a view.
/// The hero never auto-advances and never wraps; every move comes from a swipe or a control.
public nonisolated enum DiscoverFeaturePaging {

    /// Hero paging shows at most three distinct eligible features (CK-267 first iteration).
    public static let maximumFeatureCount = 3

    /// The items eligible for the hero, capped at `maximumFeatureCount`.
    public static func features<Item: Identifiable>(from items: [Item]) -> [Item] {
        var seen = Set<Item.ID>()
        // A lazy filter's predicate may be evaluated more than once by collection traversal.
        // Deduplication is stateful, so keep it in a single eager pass.
        var result: [Item] = []
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
            if result.count == maximumFeatureCount { break }
        }
        return result
    }

    /// Preserve the visible ID on reordering, otherwise fall back to the first eligible item.
    /// Nil hides the module.
    public static func selection<ID: Equatable>(currentID: ID?, in items: [ID]) -> Int? {
        guard !items.isEmpty else { return nil }
        return currentID.flatMap { items.firstIndex(of: $0) } ?? 0
    }

    public static func swipeDelta(horizontal: Double, vertical: Double, rightToLeft: Bool) -> Int? {
        guard abs(horizontal) >= 44, abs(horizontal) > abs(vertical) * 1.4 else { return nil }
        let forward = rightToLeft ? horizontal > 0 : horizontal < 0
        return forward ? 1 : -1
    }

    /// Moves the selection for a swipe or page-control activation. The hero does not wrap:
    /// moving past either end stays put, matching native paging.
    public static func moved(index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index + delta, 0), count - 1)
    }
}
