import SwiftUI
import XCTest
@testable import Jimmy

@MainActor
final class JimmyQueuePaintTests: XCTestCase {
    func testNilAlwaysKeepsLegacyQueuePaint() {
        for paint in JimmyQueuePaint.allCases {
            XCTAssertNil(paint.rgb(in: nil, increased: false))
            XCTAssertNil(paint.rgb(in: nil, increased: true))
        }
        for scheme in [ColorScheme.light, .dark] {
            for increased in [false, true] {
                let paint = JimmyDesign.QueuePalette(scheme: scheme, theme: nil, increased: increased)
                XCTAssertFalse(paint.isNamed)
                XCTAssertNil(paint.outline)
            }
        }
    }

    func testCatalogAndCustomQueueRolesAreExactAndReadable() throws {
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/suite-theme-correctness.json")
        let fixture = try JSONDecoder().decode(JimmyThemeCatalog.self, from: Data(contentsOf: file))
        let base = try XCTUnwrap(fixture.presets.first { $0.id == "nightshade" })
        var draft = base.palette.normal
        draft["accent"] = "#D6BBFF"
        let custom = try JimmyThemeValidation.build(from: draft, scheme: base.scheme).get()
        XCTAssertEqual(JimmyQueuePaint.signal.rgb(in: custom, increased: false)?.string, "#D6BBFF")
        let expected: [(JimmyQueuePaint, JimmyThemeRole)] = [
            (.canvas, .background), (.row, .surface), (.current, .main), (.text, .text),
            (.muted, .muted), (.signal, .accent), (.control, .surface), (.controlInk, .accent),
            (.currentControl, .accentFill), (.currentControlInk, .onAccent), (.outline, .outline)
        ]
        XCTAssertEqual(expected.count, JimmyQueuePaint.allCases.count)
        for palette in catalog.presets.map(\.palette) + [custom] {
            for increased in [false, true] {
                for (paint, role) in expected {
                    XCTAssertEqual(paint.rgb(in: palette, increased: increased), palette.rgb(role, increased: increased))
                }
                for surface in [JimmyQueuePaint.canvas, .row, .current] {
                    let fill = try XCTUnwrap(surface.rgb(in: palette, increased: increased))
                    for paint in [JimmyQueuePaint.text, .muted, .signal, .outline, .controlInk] {
                        let ink = try XCTUnwrap(paint.rgb(in: palette, increased: increased))
                        let floor: Double = paint == .outline ? (increased ? 4.5 : 3) : (increased || paint == .text ? 7 : 4.5)
                        XCTAssertGreaterThanOrEqual(ink.contrast(fill), floor)
                    }
                    let button = try XCTUnwrap(JimmyQueuePaint.currentControl.rgb(in: palette, increased: increased))
                    let glyph = try XCTUnwrap(JimmyQueuePaint.currentControlInk.rgb(in: palette, increased: increased))
                    XCTAssertGreaterThanOrEqual(button.contrast(fill), 3)
                    XCTAssertGreaterThanOrEqual(button.contrast(glyph), increased ? 7 : 4.5)
                }
            }
        }
    }
}
