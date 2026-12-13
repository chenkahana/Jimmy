import UIKit
import XCTest
@testable import Jimmy

/// Metadata text (Queue rows and totals, Episode Detail) must reach WCAG 4.5:1 on every page background,
/// in both appearances, with and without Increase Contrast.
@MainActor
final class MutedTextContrastTests: XCTestCase {
    func testMutedTextPassesOnPageBackgroundsInEveryAppearance() {
        let backgrounds: [UIColor] = [.systemBackground, .systemGroupedBackground, .secondarySystemGroupedBackground]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = contrast }
                let text = sRGB(JimmyDesign.Palette.mutedTextUIColor, traits)
                for background in backgrounds {
                    let ratio = text.contrast(with: sRGB(background, traits))
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(style.rawValue) \(contrast.rawValue) \(background)")
                }
            }
        }
    }

    func testIncreaseContrastMakesMutedTextStronger() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let normal = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = .normal }
            let high = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = .high }
            let page = sRGB(.systemBackground, normal)
            XCTAssertGreaterThan(
                sRGB(JimmyDesign.Palette.mutedTextUIColor, high).contrast(with: page),
                sRGB(JimmyDesign.Palette.mutedTextUIColor, normal).contrast(with: page)
            )
        }
    }

    private func sRGB(_ color: UIColor, _ traits: UITraitCollection) -> ArtworkContrast {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(alpha, 1, "Contrast is measured on opaque colors")
        return ArtworkContrast(red: red, green: green, blue: blue)
    }
}
