import Foundation
import JimmyKit
import SwiftUI
import XCTest
@testable import Jimmy

/// Renders the real production component, with fake episode records confined to the test bundle.
@MainActor
final class DiscoverFeatureRenderTests: XCTestCase {
    func testNativeFeatureRendersAtPhoneWidthsAndAccessibilitySizes() throws {
        let cases: [(String, Int, CGFloat, DynamicTypeSize, ColorScheme, Bool, LayoutDirection)] = [
            ("empty-compact", 0, 320, .large, .light, false, .leftToRight),
            ("single-compact", 1, 320, .large, .light, false, .leftToRight),
            ("multiple-large", 3, 430, .large, .dark, false, .leftToRight),
            ("multiple-compact-accessibility-reduced-motion", 3, 320, .accessibility5, .dark, true, .rightToLeft),
        ]
        for (name, count, width, size, scheme, reduceMotion, direction) in cases {
            let section = try fixture(count: count)
            let content = VStack(alignment: .leading, spacing: 16) {
                Text("Discover").font(.largeTitle.bold())
                if let section { DiscoverFeaturedEpisodes(section: section) }
                Text("Browse Topics").font(.headline)
            }
            .padding(16)
            .frame(width: width, alignment: .leading)
            .background(JimmyDesign.Palette.canvas)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
            .environment(\.accessibilityReduceMotion, reduceMotion)
            .environment(\.layoutDirection, direction)
            let renderer = ImageRenderer(content: content)
            let image = try XCTUnwrap(renderer.uiImage, name)
            XCTAssertEqual(image.size.width, width, name)
            let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData(), name), uniformTypeIdentifier: "public.png")
            attachment.name = "ck267-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func fixture(count: Int) throws -> DiscoverRecommendationAdapter.Section? {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let episodes: [[String: Any]] = (0..<count).map { index in
            let title = index == 0 ? "How whales find each other across a dark ocean" : "Episode \(index + 1)"
            return [
                "canonicalFeed": "https://show\(index).example.test/feed", "publisherGUID": "episode-\(index)",
                "publisherEpisodeReference": "test", "title": title, "show": "Example Show", "host": "Example Host",
                "sourceURL": "https://show\(index).example.test/episode", "licenseTitle": "Example license",
                "licenseURL": "https://show\(index).example.test/license", "mediaUnaltered": true,
                "kind": "full", "kindEvidence": "test", "language": "en", "languageEvidence": "test",
                "publishedAt": "2027-01-10T00:00:00Z", "dateEvidence": "test",
                "enclosure": "https://show\(index).example.test/audio.mp3", "mediaStatus": "verifiedPlayable",
                "mediaVerifiedAt": "2027-01-12T00:00:00Z", "mediaVerificationReference": "test",
                "rightsReference": "test", "editorialRank": index + 1,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "decision": "approved", "scope": "editorial", "approvalReference": "test only",
            "approvedAt": "2027-01-13T00:00:00Z", "validUntil": "2027-02-01T00:00:00Z", "episodes": episodes,
        ])
        let presentation = DiscoverRecommendationAdapter.present(
            approvedSnapshotData: data, isOnline: true, language: .english, now: now,
            playbackVerified: true, requiredScope: .editorial
        )
        // Zero is an adapter rejection; produce an empty native view without enabling the production gates.
        if count == 0 {
            XCTAssertEqual(presentation, .hidden(.noEligibleEpisodes))
            return nil
        }
        return try XCTUnwrap(presentation.section)
    }
}
