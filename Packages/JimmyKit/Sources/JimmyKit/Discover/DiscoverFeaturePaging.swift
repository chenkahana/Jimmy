import Foundation

/// Paging state for Discover's featured-episode hero (CK-267). Pure and nonisolated so the
/// single/multiple/empty, refresh and cap rules are unit-testable without rendering a view.
/// The hero never auto-advances and never wraps; every move comes from a swipe or a control.
public nonisolated enum DiscoverFeaturePaging {

    /// Hero paging shows at most three distinct eligible features (CK-267 first iteration).
    public static let maximumFeatureCount = 3

    /// The items eligible for the hero, capped at `maximumFeatureCount`.
    public static func features<ID>(from items: [ID]) -> [ID] {
        Array(items.prefix(maximumFeatureCount))
    }

    /// Resolves which item should be visible. The visible ID survives a refresh when it is
    /// still eligible, so a re-rank never slides the feature out from under the listener.
    /// When it is gone, the previous position is clamped into range. Nil hides the module.
    public static func selection<ID: Hashable>(
        currentID: ID?, in items: [ID], previouslySelectedIndex: Int = 0
    ) -> Int? {
        guard !items.isEmpty else { return nil }
        if let currentID, let index = items.firstIndex(of: currentID) {
            return index
        }
        return min(max(previouslySelectedIndex, 0), items.count - 1)
    }

    /// Page controls are only meaningful with more than one feature.
    public static func showsControls<ID>(items: [ID]) -> Bool {
        items.count > 1
    }

    /// Moves the selection for a swipe or page-control activation. The hero does not wrap:
    /// moving past either end stays put, matching native paging.
    public static func moved(index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index + delta, 0), count - 1)
    }
}
