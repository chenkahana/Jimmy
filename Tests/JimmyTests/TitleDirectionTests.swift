import SwiftUI
import XCTest
@testable import Jimmy

@MainActor
final class TitleDirectionTests: XCTestCase {
    func testATitleReadsInTheDirectionOfItsFirstLetter() {
        for interface in [LayoutDirection.leftToRight, .rightToLeft] {
            XCTAssertEqual("108: הדרך הארוכה with Dana".readingDirection(default: interface), .rightToLeft)
            XCTAssertEqual("\"The Long Way\" עם דנה".readingDirection(default: interface), .leftToRight)
        }
    }

    func testATitleWithoutLettersFollowsTheInterface() {
        XCTAssertEqual("#108".readingDirection(default: .rightToLeft), .rightToLeft)
        XCTAssertEqual("#108".readingDirection(default: .leftToRight), .leftToRight)
        XCTAssertEqual("".readingDirection(default: .rightToLeft), .rightToLeft)
    }
}
