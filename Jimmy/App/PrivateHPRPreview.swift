import CryptoKit
import Foundation
import JimmyKit

/// An explicitly flagged internal build is required. Setting a preference in an ordinary
/// Debug, Release or TestFlight build cannot add a catalog or enable playback.
nonisolated enum PrivateHPRPreview {
    static let optInKey = "privateHPRPreview.ttsOptIn"
    static let lastEpisodeKey = "lastPlayingEpisodeID"
    // Deliberately not a UUID: a public build, older build or legacy import cannot restore
    // this as a Store episode. The marker is tied to this exact candidate and media receipt.
    static let restoreMarker = "private-hpr-4787:1402094a"
    static let positionKey = "privateHPRPreview.hpr4787.position.1402094a"
    static let playbackID = UUID(uuidString: "e1b127e0-4bbf-4cc0-adda-6bcbaf107f47")!

    static var buildEnabled: Bool {
#if JIMMY_PRIVATE_HPR_PREVIEW
        true
#else
        false
#endif
    }

    static func mayOffer(buildEnabled: Bool, language: String, now: Date) -> Bool {
        buildEnabled && language == "en" && now >= verifiedAt && now < validUntil
    }

    static func section(buildEnabled: Bool, optedIn: Bool, online: Bool, language: String, now: Date) -> DiscoverRecommendationAdapter.Section? {
        guard mayOffer(buildEnabled: buildEnabled, language: language, now: now) else { return nil }
        return section(optedIn: optedIn, online: online, now: now, data: approvedSnapshot)
    }

    private static func section(optedIn: Bool, online: Bool, now: Date, data: Data?) -> DiscoverRecommendationAdapter.Section? {
        let section = DiscoverRecommendationAdapter.present(
            approvedSnapshotData: data, isOnline: online, language: .english, now: now,
            playbackVerified: true, requiredScope: .englishTopicPilot, pilotOptIn: optedIn
        ).section
        guard let section, section.cards.count == 1, let card = section.cards.first,
              card.id == .init(feed: FeedURLNormalizer.key(for: feed), guid: enclosure.absoluteString),
              card.sourceURL == source, card.licenseURL == license, card.show == publisher,
              card.host == "Archer72", card.title == title else { return nil }
        return section
    }

    static func currentCard(defaults: UserDefaults = .standard, locale: Locale = .current, now: Date = .now) -> DiscoverRecommendationAdapter.Card? {
        section(buildEnabled: buildEnabled, optedIn: defaults.bool(forKey: optInKey), online: true,
                language: locale.language.languageCode?.identifier ?? "", now: now)?.cards.first
    }

    static func episode(for card: DiscoverRecommendationAdapter.Card) -> JimmyKit.Episode {
        // This is player-only identity, not a Store ID or a substitute for the RSS GUID.
        JimmyKit.Episode(id: playbackID, title: card.title, publishedDate: publishedAt, isNew: false)
    }

    enum RestoreTarget: Equatable {
        case none, privatePreview, library(UUID)
    }

    static func restoreTarget(in defaults: UserDefaults) -> RestoreTarget {
        guard defaults.bool(forKey: "autoRestoreLastEpisode"),
              let marker = defaults.string(forKey: lastEpisodeKey) else { return .none }
        if marker == restoreMarker { return .privatePreview }
        if let episodeID = UUID(uuidString: marker) { return .library(episodeID) }
        return .none
    }

    static func savedPosition(in defaults: UserDefaults) -> TimeInterval {
        let value = defaults.double(forKey: positionKey)
        return value.isFinite ? min(max(0, value), mediaDuration) : 0
    }

    static let publisher = "Hacker Public Radio"
    static let publisherURL = URL(string: "https://hackerpublicradio.org/about.html")!
    private static let title = "Is Piper TTS still open source in 2026?"
    private static let feed = URL(string: "https://hackerpublicradio.org/hpr_mp3_rss.php")!
    private static let source = URL(string: "https://hackerpublicradio.org/eps/hpr4787/index.html")!
    private static let license = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!
    private static let enclosure = URL(string: "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4787/hpr4787.mp3")!
    private static let mediaSHA256 = "1402094aa74bbb69225580fe4f1f449e1eab3adeb7e9f69549fea8d8140f1b61"
    private static let mediaBytes = 6_508_755
    private static let mediaDuration: TimeInterval = 813.36
    private static let publishedAt = date("2026-12-08T00:00:00Z")
    private static let verifiedAt = date("2026-12-13T05:26:32Z")
    private static let validUntil = date("2026-12-27T00:00:00Z")

    private static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private static var approvedSnapshot: Data? {
#if JIMMY_PRIVATE_HPR_PREVIEW
        // Exact, dated, owner-approved source only. No mutable catalog or network discovery.
        let receipt: [String: Any] = [
            "canonicalFeed": feed.absoluteString, "publisherGUID": enclosure.absoluteString,
            "publisherEpisodeReference": "HPR4787", "title": title, "show": publisher, "host": "Archer72",
            "sourceURL": source.absoluteString, "licenseTitle": "CC BY-SA 4.0", "licenseURL": license.absoluteString,
            "mediaUnaltered": true, "kind": "full", "kindEvidence": "Publisher numbered full episode and MP3 enclosure",
            "language": "en", "languageEvidence": "Publisher MP3 RSS channel en-us",
            "publishedAt": "2026-12-08T00:00:00Z", "dateEvidence": "Exact publisher RSS pubDate",
            "duration": mediaDuration, "enclosure": enclosure.absoluteString, "mediaStatus": "verifiedPlayable",
            "mediaVerifiedAt": "2026-12-13T05:26:32Z", "mediaVerificationReference": "SHA-256 " + mediaSHA256,
            "rightsReference": "Episode page rel=license CC BY-SA 4.0", "topicEvidence": [DiscoverRecommendationAdapter.pilotTopic: 3]
        ]
        return try? JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "decision": "approved", "scope": "englishTopicPilot",
            "approvalReference": "Chen, HPR4787 only, private preview approved 2026-12-13",
            "approvedAt": "2026-12-13T05:27:00Z", "validUntil": "2026-12-27T00:00:00Z",
            "episodes": [receipt]
        ])
#else
        nil
#endif
    }

    enum MediaError: Error {
        case noVerifiedCopy, invalidResponse, changedMedia
    }

    /// No outbound request on opt-in, render or restore. Only an explicit Play may fetch media.
    /// The AVPlayer receives the unmodified bytes only after verifying the dated receipt.
    static func verifiedLocalMedia(allowDownload: Bool) async throws -> URL {
        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let file = cache.appendingPathComponent("private-hpr4787-1402094a.mp3")
        if let data = try? Data(contentsOf: file, options: .mappedIfSafe), mediaMatches(data) {
            return file
        }
        guard allowDownload else { throw MediaError.noVerifiedCopy }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 45
        let session = URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: enclosure)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "audio/mpeg", http.url.map(isApprovedMediaURL) == true else {
            throw MediaError.invalidResponse
        }
        let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == mediaBytes else { throw MediaError.changedMedia }
        let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
        guard mediaMatches(data) else { throw MediaError.changedMedia }
        try data.write(to: file, options: .atomic)
        return file
    }

    static func isApprovedMediaURL(_ url: URL) -> Bool {
        if url == enclosure { return true }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host, host.hasSuffix(".mirror.hackerpublicradio.org"),
              parts.path == "/eps/hpr4787/hpr4787.mp3", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return false }
        return true
    }

    private static func mediaMatches(_ data: Data) -> Bool {
        guard data.count == mediaBytes else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", Int($0)) }.joined() == mediaSHA256
    }

    private nonisolated final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(PrivateHPRPreview.isApprovedMediaURL) == true ? request : nil)
        }
    }
}
