import JimmyKit
import SwiftUI

@MainActor
@Observable
final class CK267Probe {
    static let shared = CK267Probe()
    private var receipt = "armed"
    static var motionReceipt: String { shared.receipt }
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-ck267FixtureProof") }
    static func record(reduced: Bool, animated: Bool) { shared.receipt = "reduced=\(reduced);animated=\(animated)" }

    static var section: DiscoverRecommendationAdapter.Section? {
        let titles = ["Fixture: Voices beneath the surface", "Fixture: The night sky", "Fixture: Life at low tide"]
        let episodes: [[String: Any]] = titles.enumerated().map { index, title in
            let site = "https://ck267-\(index).example.test"
            return ["canonicalFeed": "\(site)/feed", "publisherGUID": "episode-\(index)",
                    "publisherEpisodeReference": "fixture only", "title": title,
                    "show": "Synthetic show \(index + 1)", "host": "Synthetic host",
                    "sourceURL": "\(site)/episode", "licenseTitle": "Synthetic license",
                    "licenseURL": "\(site)/license", "mediaUnaltered": true,
                    "kind": "full", "kindEvidence": "fixture only", "language": "en",
                    "languageEvidence": "fixture only", "publishedAt": "2027-01-10T00:00:00Z",
                    "dateEvidence": "fixture only", "enclosure": "\(site)/audio.mp3",
                    "mediaStatus": "verifiedPlayable", "mediaVerifiedAt": "2027-01-12T00:00:00Z",
                    "mediaVerificationReference": "fixture only", "rightsReference": "fixture only",
                    "editorialRank": index + 1]
        }
        let snapshot: [String: Any] = ["schemaVersion": 1, "decision": "approved", "scope": "editorial",
            "approvalReference": "fixture only", "approvedAt": "2027-01-13T00:00:00Z",
            "validUntil": "2027-02-01T00:00:00Z", "episodes": episodes]
        return DiscoverRecommendationAdapter.present(
            approvedSnapshotData: try? JSONSerialization.data(withJSONObject: snapshot),
            isOnline: true, language: .english, now: Date(timeIntervalSince1970: 1_800_000_000),
            playbackVerified: true, requiredScope: .editorial
        ).section
    }

    static var charts: [PodcastSearchResult] {
        (1...12).map { index in
            PodcastSearchResult(id: index, title: "Fixture chart show \(index)", author: "Synthetic publisher",
                feedURL: URL(string: "https://ck267-chart.example.test/\(index)")!, artworkURL: nil,
                description: "Fixture", genre: "Fixture topic \(index)", trackCount: 1)
        }
    }
}
