import UIKit
import XCTest
@testable import Jimmy

final class JimmyTypographyTests: XCTestCase {
    @MainActor func testAppRegistersEveryNunitoWeight() {
        let app = Bundle(for: AppModel.self)
        let fonts = JimmyFontWeight.allCases.map(\.rawValue)
        XCTAssertEqual(Set(app.object(forInfoDictionaryKey: "UIAppFonts") as? [String] ?? []), Set(fonts.map { "\($0).ttf" }))
        for name in fonts {
            XCTAssertNotNil(app.url(forResource: name, withExtension: "ttf"), "Missing bundled font \(name)")
            XCTAssertEqual(UIFont(name: name, size: 17)?.fontName, name)
        }
    }

    @MainActor func testEmbeddedWatchKeepsAppVersion() throws {
        let app = Bundle(for: AppModel.self)
        let watch = try XCTUnwrap(Bundle(url: app.bundleURL.appendingPathComponent("Watch/JimmyWatch.app")))
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let expected = try XCTUnwrap(app.object(forInfoDictionaryKey: key) as? String)
            XCTAssertEqual(watch.object(forInfoDictionaryKey: key) as? String, expected, key)
        }
    }
}
