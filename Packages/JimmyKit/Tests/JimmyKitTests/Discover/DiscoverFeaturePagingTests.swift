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
        #expect(Paging.moved(index: 0, by: 1, count: 0) == 0)
    }

    @Test func singleFixtureSelectsItAndHidesControls() {
        let items = ["only"]
        #expect(Paging.selection(currentID: nil, in: items) == 0)
        #expect(Paging.moved(index: 0, by: 1, count: 1) == 0)
        #expect(Paging.moved(index: 0, by: -1, count: 1) == 0)
    }

    @Test func multipleFixturesShowControlsAndClampWithoutWrapping() {
        let items = ["a", "b", "c"]
        #expect(Paging.moved(index: 0, by: 1, count: 3) == 1)
        #expect(Paging.moved(index: 0, by: -1, count: 3) == 0)
        #expect(Paging.moved(index: 2, by: 1, count: 3) == 2)
    }

    @Test func refreshPreservesVisibleIDWhenStillEligible() {
        // A refresh re-ordered and inserted candidates; the visible feature must not jump.
        #expect(Paging.selection(currentID: "b", in: ["a", "b", "c"]) == 1)
        #expect(Paging.selection(currentID: "b", in: ["x", "a", "b"]) == 2)
    }

    @Test func refreshFallsBackToFirstWhenSelectionDisappears() {
        #expect(Paging.selection(currentID: "gone", in: ["a", "b"]) == 0)
    }

    @Test func swipeRespectsLayoutDirectionAndLetsVerticalDragsGo() {
        #expect(Paging.swipeDelta(horizontal: -80, vertical: 15, rightToLeft: false) == 1)
        #expect(Paging.swipeDelta(horizontal: 80, vertical: 15, rightToLeft: false) == -1)
        #expect(Paging.swipeDelta(horizontal: 80, vertical: 15, rightToLeft: true) == 1)
        #expect(Paging.swipeDelta(horizontal: -80, vertical: 15, rightToLeft: true) == -1)
        #expect(Paging.swipeDelta(horizontal: 70, vertical: 64, rightToLeft: false) == nil)
        #expect(Paging.swipeDelta(horizontal: 36, vertical: 2, rightToLeft: false) == nil)
    }

    @Test func heroCapsAtThreeDistinctFeatures() {
        struct Feature: Identifiable { let id: String }
        let items = ["a", "a", "b", "c", "d"].map { Feature(id: $0) }
        #expect(Paging.features(from: items).map(\.id) == ["a", "b", "c"])
        #expect(Paging.maximumFeatureCount == 3)
    }
}
