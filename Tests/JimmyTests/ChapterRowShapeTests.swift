import XCTest
@testable import Jimmy

/// The chapter highlight stays concentric with the panel it sits in: inner radius = outer radius minus inset.
@MainActor
final class ChapterRowShapeTests: XCTestCase {
    func testHighlightRadiusIsThePanelRadiusMinusItsInset() {
        XCTAssertEqual(ChapterRow.highlightRadius, BottomPanelStyle.cornerRadius - JimmyDesign.Spacing.md)
        XCTAssertEqual(ChapterRow.highlightRadius, 16)
    }
}
