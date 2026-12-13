import Foundation
import Testing
@testable import JimmyKit

/// Fixture-proof for the CK-267 hero pager: empty, single and multiple feature sets,
/// selection preservation across refresh, and the non-wrapping clamp. Fixed inputs only;
/// nothing here reads the network, the clock or a live catalog.
struct DiscoverFeaturePagingTests {
    private typealias Paging = DiscoverFeaturePaging

    @Test func emptyFixtureHidesModule() {
        let items = [Int]()
        #expect(Paging.selection(currentID: nil, in: items) == nil)
        #expect(Paging.showsControls(items: items) == false)
        #expect(Paging.features(from: items) == [])
        #expect(Paging.moved(index: 0, by: 1, count: 0) == 0)
    }

    @Test func singleFixtureSelectsItAndHidesControls() {
        let items = ["only"]
        #expect(Paging.selection(currentID: nil, in: items) == 0)
        #expect(Paging.showsControls(items: items) == false)
        #expect(Paging.moved(index: 0, by: 1, count: 1) == 0)
        #expect(Paging.moved(index: 0, by: -1, count: 1) == 0)
    }

    @Test func multipleFixturesShowControlsAndClampWithoutWrapping() {
        let items = ["a", "b", "c"]
        #expect(Paging.showsControls(items: items))
        #expect(Paging.moved(index: 0, by: 1, count: 3) == 1)
        #expect(Paging.moved(index: 0, by: -1, count: 3) == 0)
        #expect(Paging.moved(index: 2, by: 1, count: 3) == 2)
    }

    @Test func refreshPreservesVisibleIDWhenStillEligible() {
        // A refresh re-ordered and inserted candidates; the visible feature must not jump.
        #expect(Paging.selection(currentID: "b", in: ["a", "b", "c"]) == 1)
        #expect(Paging.selection(currentID: "b", in: ["x", "a", "b"]) == 2)
    }

    @Test func refreshClampsPreviousPositionWhenSelectionDisappears() {
        #expect(Paging.selection(currentID: "gone", in: ["a", "b"], previouslySelectedIndex: 5) == 1)
        #expect(Paging.selection(currentID: "gone", in: ["a", "b"], previouslySelectedIndex: -1) == 0)
    }

    @Test func heroCapsAtThreeDistinctFeatures() {
        #expect(Paging.features(from: ["a", "b", "c", "d"]) == ["a", "b", "c"])
        #expect(Paging.features(from: ["a"]) == ["a"])
        #expect(Paging.maximumFeatureCount == 3)
    }
}
