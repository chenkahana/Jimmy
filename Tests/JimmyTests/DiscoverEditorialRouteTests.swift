import Foundation
import JimmyKit
import XCTest
@testable import Jimmy

@MainActor
final class DiscoverEditorialRouteTests: XCTestCase {
    func testNoProductionActivationInThisBuild() {
        XCTAssertFalse(DiscoverEditorialRoute.productionPlaybackVerified)
        XCTAssertNil(DiscoverEditorialRoute.productionSnapshot())
    }

    func testOfferRejectsOfflineExpiredUnverifiedAndPrivatePilot() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func offer(_ scope: String = "editorial", state: String = "approved", online: Bool = true,
                   verified: Bool = true, date: Date = now) throws -> DiscoverRecommendationAdapter.Section? {
            let data = try snapshot(scope: scope, state: state)
            return DiscoverEditorialRoute.offer(from: data, online: online, language: "en", now: date,
                                                playbackVerified: verified)
        }
        XCTAssertEqual(try offer()?.cards.count, 1)
        XCTAssertNil(try offer("englishTopicPilot"))
        XCTAssertNil(try offer(state: "pending-review"))
        XCTAssertNil(try offer(online: false))
        XCTAssertNil(try offer(verified: false))
        XCTAssertNil(try offer(date: now.addingTimeInterval(30 * 86_400)))
        let card = try XCTUnwrap(try offer()?.cards.first)
        let playback = DiscoverEditorialRoute.playerEpisode(card)
        XCTAssertNotEqual(playback.id, PrivateHPRPreview.playbackID)
        XCTAssertEqual(playback.id, DiscoverEditorialRoute.playerEpisode(card).id)
        XCTAssertNil(playback.audioURL)
        XCTAssertNil(playback.podcastID)
    }

    private func snapshot(scope: String, state: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "decision": state, "scope": scope, "approvalReference": "test only",
            "approvedAt": "2027-01-13T00:00:00Z", "validUntil": "2027-02-01T00:00:00Z",
            "episodes": [[
                "canonicalFeed": "https://publisher.example.test/rss", "publisherGUID": "opaque-ID",
                "publisherEpisodeReference": "test", "title": "Sample Episode", "show": "Sample Show", "host": "Test Host",
                "sourceURL": "https://publisher.example.test/show", "licenseTitle": "CC BY-SA 4.0",
                "licenseURL": "https://creativecommons.org/licenses/by-sa/4.0/", "mediaUnaltered": true,
                "kind": "full", "kindEvidence": "test", "language": "en", "languageEvidence": "test",
                "publishedAt": "2027-01-10T00:00:00Z", "dateEvidence": "test", "editorialRank": 1,
                "enclosure": "https://publisher.example.test/audio.mp3", "mediaStatus": "verifiedPlayable",
                "mediaVerifiedAt": "2027-01-12T00:00:00Z", "mediaVerificationReference": "test", "rightsReference": "test",
                "mediaBytes": 10, "mediaSHA256": String(repeating: "a", count: 64),
            ]],
        ])
    }
}
