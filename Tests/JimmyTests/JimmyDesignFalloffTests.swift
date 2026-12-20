import XCTest
@testable import Jimmy

final class JimmyDesignFalloffTests: XCTestCase {
    func testEasedFadeIsClampedMonotoneAndSofterAtBothEnds() {
        let samples = (-1...9).map { JimmyDesignFalloff.opacity(at: Double($0) / 8) }
        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 1)
        XCTAssertEqual(samples, samples.sorted())
        XCTAssertEqual(JimmyDesignFalloff.opacity(at: 0.5), 0.5)
        XCTAssertLessThan(JimmyDesignFalloff.opacity(at: 0.125), 0.125)
        XCTAssertGreaterThan(JimmyDesignFalloff.opacity(at: 0.875), 0.875)
        for fraction in (0...8).map({ Double($0) / 8 }) {
            XCTAssertEqual(JimmyDesignFalloff.opacity(at: fraction) + JimmyDesignFalloff.opacity(at: 1 - fraction),
                           1, accuracy: 1e-12)
        }
    }
}
