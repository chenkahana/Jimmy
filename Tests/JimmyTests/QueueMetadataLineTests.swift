import XCTest
@testable import Jimmy

@MainActor
final class QueueMetadataLineTests: XCTestCase {
    func testEachPartIsIsolatedSoRightToLeftTitlesCannotReorderNumbers() {
        let line = QueueTimeFormat.line(["לוינסון על הבוקר", "7 min left", "1d"])
        XCTAssertEqual(line, "\u{2068}לוינסון על הבוקר\u{2069} · \u{2068}7 min left\u{2069} · \u{2068}1d\u{2069}")
    }

    func testARightToLeftInterfaceSetsTheLinesDirection() {
        let line = QueueTimeFormat.line(["היום", "45 דק׳"], rightToLeft: true)
        XCTAssertEqual(line, "\u{200F}\u{2068}היום\u{2069} · \u{2068}45 דק׳\u{2069}")
    }

    func testEmptyLineIsEmpty() {
        XCTAssertEqual(QueueTimeFormat.line([]), "")
        XCTAssertEqual(QueueTimeFormat.line([], rightToLeft: true), "")
    }
}
