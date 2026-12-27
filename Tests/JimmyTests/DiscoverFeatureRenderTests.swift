import Foundation
import JimmyKit
import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

/// Renders the real production component, with fake episode records confined to the test bundle.
@MainActor
final class DiscoverFeatureRenderTests: XCTestCase {
    func testEmptyCompact() throws {
        try render("empty-compact", count: 0, width: 320, size: .large,
                   scheme: .light, reduceMotion: false, direction: .leftToRight)
    }

    func testSingleCompact() throws {
        try render("single-compact", count: 1, width: 320, size: .large,
                   scheme: .light, reduceMotion: false, direction: .leftToRight)
    }

    func testMultipleLarge() throws {
        try render("multiple-large", count: 3, width: 430, size: .large,
                   scheme: .dark, reduceMotion: false, direction: .leftToRight)
    }

    func testMultipleCompactHebrewAX5ReduceMotion() throws {
        try render("multiple-compact-accessibility-reduced-motion", count: 3, width: 320, size: .accessibility5,
                   scheme: .dark, reduceMotion: true, direction: .rightToLeft)
    }

    private func render(_ name: String, count: Int, width: CGFloat, size: DynamicTypeSize,
                        scheme: ColorScheme, reduceMotion: Bool, direction: LayoutDirection) throws {
        let hebrew = direction == .rightToLeft
        let section = try fixture(count: count, hebrew: hebrew, name: name)
        let artwork = testArtwork()
        let content = VStack(alignment: .leading, spacing: 16) {
            Text("Discover").font(.largeTitle.bold())
            if let section {
                DiscoverFeaturedEpisodes(
                    section: section, reduceMotionOverride: reduceMotion, verifiedArtwork: { _ in artwork },
                    actionsForEpisode: { _ in
                        .init(open: {}, play: {}, follow: {}, isLoadingAudio: false,
                              isFollowing: false, isUpdatingFollow: false)
                    }
                )
            }
            Text("Browse Topics").font(.headline)
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .background(JimmyDesign.Palette.canvas)
        .environment(\.dynamicTypeSize, size)
        .environment(\.colorScheme, scheme)
        .environment(\.layoutDirection, direction)
        .environment(\.locale, Locale(identifier: hebrew ? "he" : "en"))
        // The first render on a slow, freshly booted simulator can come back without readable pixels, so render again.
        var png: Data?
        for _ in 0..<3 where png == nil {
            let image = try XCTUnwrap(ImageRenderer(content: content).uiImage, "CK267_RENDER_IMAGE: \(name)")
            XCTAssertEqual(image.size.width, width, "CK267_RENDER_WIDTH: \(name)")
            png = image.pngData()
        }
        let attachment = XCTAttachment(data: try XCTUnwrap(png, "CK267_RENDER_PNG: \(name)"), uniformTypeIdentifier: "public.png")
        attachment.name = "ck267-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // Original synthetic composition, not imported mockup or publisher assets.
    private func testArtwork() -> Image {
        let size = CGSize(width: 640, height: 300)
        let uiImage = UIGraphicsImageRenderer(size: size).image { renderer in
            let ctx = renderer.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            UIColor(red: 0.02, green: 0.09, blue: 0.21, alpha: 1).setFill()
            ctx.fill(bounds)
            let colors = [UIColor(red: 0.10, green: 0.82, blue: 0.78, alpha: 1).cgColor,
                          UIColor(red: 0.09, green: 0.14, blue: 0.34, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: 430, y: 30), startRadius: 0,
                                       endCenter: CGPoint(x: 400, y: 125), endRadius: 380, options: [.drawsAfterEndLocation])
            }
            UIColor(red: 0.02, green: 0.12, blue: 0.22, alpha: 0.94).setFill()
            let whale = UIBezierPath()
            whale.move(to: CGPoint(x: 147, y: 175))
            whale.addQuadCurve(to: CGPoint(x: 490, y: 167), controlPoint: CGPoint(x: 320, y: 40))
            whale.addQuadCurve(to: CGPoint(x: 560, y: 116), controlPoint: CGPoint(x: 539, y: 155))
            whale.addQuadCurve(to: CGPoint(x: 533, y: 177), controlPoint: CGPoint(x: 567, y: 161))
            whale.addQuadCurve(to: CGPoint(x: 589, y: 191), controlPoint: CGPoint(x: 561, y: 175))
            whale.addQuadCurve(to: CGPoint(x: 492, y: 185), controlPoint: CGPoint(x: 545, y: 221))
            whale.addQuadCurve(to: CGPoint(x: 362, y: 208), controlPoint: CGPoint(x: 428, y: 219))
            whale.addQuadCurve(to: CGPoint(x: 289, y: 247), controlPoint: CGPoint(x: 317, y: 245))
            whale.addQuadCurve(to: CGPoint(x: 305, y: 207), controlPoint: CGPoint(x: 306, y: 227))
            whale.addQuadCurve(to: CGPoint(x: 147, y: 175), controlPoint: CGPoint(x: 176, y: 223))
            whale.close()
            whale.fill()
        }
        return Image(uiImage: uiImage)
    }

    private func fixture(count: Int, hebrew: Bool, name: String) throws -> DiscoverRecommendationAdapter.Section? {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let episodes: [[String: Any]] = (0..<count).map { index in
            let title = hebrew
                ? (index == 0 ? "איך לווייתנים מוצאים זה את זה באוקיינוס החשוך" : "פרק \(index + 1)")
                : (index == 0 ? "How whales find each other across a dark ocean" : "Episode \(index + 1)")
            return [
                "canonicalFeed": "https://show\(index).example.test/feed", "publisherGUID": "episode-\(index)",
                "publisherEpisodeReference": "test", "title": title, "show": hebrew ? "קולות מהים" : "Voices from the Sea", "host": hebrew ? "דנה לוי" : "Dana Levi",
                "sourceURL": "https://show\(index).example.test/episode", "licenseTitle": "CC BY-SA 4.0",
                "licenseURL": "https://show\(index).example.test/license", "mediaUnaltered": true,
                "kind": "full", "kindEvidence": "test", "language": hebrew ? "he" : "en", "languageEvidence": "test",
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
            approvedSnapshotData: data, isOnline: true, language: hebrew ? .hebrew : .english, now: now,
            playbackVerified: true, requiredScope: .editorial
        )
        // Zero is an adapter rejection; produce an empty native view without enabling the production gates.
        if count == 0 {
            XCTAssertEqual(presentation, .hidden(.noEligibleEpisodes), "CK267_EMPTY_PRESENTATION: \(name)")
            return nil
        }
        return try XCTUnwrap(presentation.section, "CK267_FIXTURE_SECTION: \(name)")
    }
}
