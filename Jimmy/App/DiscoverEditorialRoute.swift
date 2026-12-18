import AVFoundation
import CryptoKit
import Foundation
import JimmyKit

/// CK-267 only. This path cannot borrow #143's data or its opt-in and restore state.
nonisolated enum DiscoverEditorialRoute {
    typealias Adapter = DiscoverRecommendationAdapter

    // Change only after exact native proof and separate owner approval of the shipping catalog.
    static let productionPlaybackVerified = false

    static func productionSnapshot(in bundle: Bundle = .main) -> Data? {
        guard productionPlaybackVerified, !PrivateHPRPreview.buildEnabled,
              let url = bundle.url(forResource: "DiscoverApprovedCatalog", withExtension: "json"),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...(256 * 1024)).contains(size) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func offer(from data: Data, online: Bool, language: String, now: Date,
                      playbackVerified: Bool) -> Adapter.Section? {
        guard let language = Adapter.Ranker.Language(rawValue: language),
              let section = Adapter.present(approvedSnapshotData: data, isOnline: online, language: language,
                  now: now, playbackVerified: playbackVerified, requiredScope: .editorial,
                  requirePinnedMedia: true).section,
              section.shelf == .editorial else { return nil }
        return section
    }

    static func playerEpisode(_ card: Adapter.Card) -> JimmyKit.Episode {
        let values = [card.canonicalFeed.absoluteString, card.id.guid, card.enclosure.absoluteString]
        let identity = values.map { "\($0.utf8.count):\($0)" }.joined()
        let hash = Array(SHA256.hash(data: Data(("editorial-player-v1:" + identity).utf8)).prefix(16))
        let id = UUID(uuid: (hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
                             hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]))
        // Player-only object. Never persisted using this ID or pointed at unverified streaming bytes.
        return JimmyKit.Episode(id: id, title: card.title, publishedDate: card.publishedAt,
                                duration: card.duration, isNew: false)
    }

    enum VerificationError: Error { case ineligible, unexpectedResponse, changedIdentity, changedMedia }

    /// Explicit Play is the only caller. Neither rendering nor opening episode detail fetches media.
    /// Never hand the engine an unverified remote URL, or fall back to an unrelated file/item.
    @concurrent static func verifiedMedia(for card: Adapter.Card) async throws -> URL {
        guard let receipt = card.mediaReceipt else { throw VerificationError.ineligible }
        let feed = try await download(card.canonicalFeed, expectedRedirect: nil, maximumBytes: 10_000_000)
        defer { try? FileManager.default.removeItem(at: feed.url) }
        guard feed.finalURL.absoluteString == card.canonicalFeed.absoluteString else {
            throw VerificationError.changedIdentity
        }
        let data = try Data(contentsOf: feed.url, options: .mappedIfSafe)
        let parsed = try FeedParser.parse(data: data, podcastID: UUID(), feedURL: card.canonicalFeed)
        guard DiscoverEditorialIdentity.matches(card, source: feed.finalURL, parsed: parsed) else {
            throw VerificationError.changedIdentity
        }
        try Task.checkCancellation()
        let media = try await download(card.enclosure, expectedRedirect: receipt.expectedRedirect,
                                       maximumBytes: Int64(receipt.byteCount))
        defer { try? FileManager.default.removeItem(at: media.url) }
        guard media.mimeType == "audio/mpeg", media.size == receipt.byteCount else {
            throw VerificationError.changedMedia
        }
        let bytes = try Data(contentsOf: media.url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", Int($0)) }.joined()
        guard bytes.count == receipt.byteCount, digest == receipt.sha256 else { throw VerificationError.changedMedia }
        try Task.checkCancellation()
        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let file = cache.appendingPathComponent("discover-editorial-\(digest).mp3")
        if !FileManager.default.fileExists(atPath: file.path) {
            try bytes.write(to: file, options: .atomic)
        } else {
            // Never trust disk bytes based on a preset cache name (e.g. interrupted previous write).
            let cached = try Data(contentsOf: file, options: .mappedIfSafe)
            if cached != bytes { try bytes.write(to: file, options: .atomic) }
        }
        let asset = AVURLAsset(url: file)
        guard (try? await asset.load(.isPlayable)) == true else { throw VerificationError.changedMedia }
        return file
    }

    private static func download(_ url: URL, expectedRedirect: URL?, maximumBytes: Int64) async throws
        -> (url: URL, finalURL: URL, mimeType: String?, size: Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 45
        let delegate = DownloadLimits(original: url, expectedRedirect: expectedRedirect, maximumBytes: maximumBytes)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: url)
        do {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let finalURL = http.url,
                  finalURL.absoluteString == url.absoluteString || finalURL.absoluteString == expectedRedirect?.absoluteString,
                  let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, Int64(size) <= maximumBytes else { throw VerificationError.unexpectedResponse }
            return (temporary, finalURL, http.mimeType, size)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private final class DownloadLimits: NSObject, URLSessionDownloadDelegate, Sendable {
        let original: URL
        let expectedRedirect: URL?
        let maximumBytes: Int64

        init(original: URL, expectedRedirect: URL?, maximumBytes: Int64) {
            self.original = original
            self.expectedRedirect = expectedRedirect
            self.maximumBytes = maximumBytes
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard response.url?.absoluteString == original.absoluteString,
                  let expectedRedirect, request.url?.absoluteString == expectedRedirect.absoluteString else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > maximumBytes || totalBytesExpectedToWrite > maximumBytes { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}

extension AppModel {
    func playDiscoverEditorial(_ card: DiscoverEditorialRoute.Adapter.Card,
                               remainsEligible: () -> Bool) async throws {
        guard let playback, remainsEligible(), !Task.isCancelled else { return }
        let episode = DiscoverEditorialRoute.playerEpisode(card)
        playRequestCount += 1
        let request = playRequestCount
        pendingPrivateHPRPlay = nil
        if playback.isStandalone, playback.currentEpisode?.id == episode.id {
            playback.play()
            return
        }
        let file = try await DiscoverEditorialRoute.verifiedMedia(for: card)
        guard request == playRequestCount, remainsEligible(), !Task.isCancelled else { return }
        let installed = await playback.loadStandalone(
            episode: episode, file: file, position: 0, startPlaying: true, publisher: card.show,
            canCommit: { request == self.playRequestCount && !Task.isCancelled && remainsEligible() },
            savePosition: { _ in }
        )
        if !installed, request == playRequestCount, remainsEligible(), !Task.isCancelled {
            throw DiscoverEditorialRoute.VerificationError.changedMedia
        }
    }
}
