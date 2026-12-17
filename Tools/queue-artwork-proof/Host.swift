import CoreGraphics
import Foundation
import ImageIO
import os
import Observation

// The proof runner appends the production cache unchanged. Only the UIKit image and
// unused SwiftUI observation interfaces are adapted for a macOS command-line process.
nonisolated protocol ObservableObject: AnyObject {}
nonisolated enum UIApplication {
    static let didReceiveMemoryWarningNotification = Notification.Name("synthetic-unused")
}
nonisolated final class UIImage: @unchecked Sendable {
    let dimensions: [Int]
    init?(data: Data) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        dimensions = [image.width, image.height]
    }
}

nonisolated final class BlockedTransport: URLProtocol, @unchecked Sendable {
    private static let state = OSAllocatedUnfairLock(initialState: 0)
    static var attempts: Int { state.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.state.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@main struct QueueArtworkDiskProof {
    struct Failure: Error { let check: String }

    static func checked(_ condition: Bool, _ label: String) throws {
        guard condition else { throw Failure(check: label) }
    }

    nonisolated static func config(offline: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        if offline { config.protocolClasses = [BlockedTransport.self] }
        return config
    }

    @MainActor static func main() async {
        do { try await run() } catch let e as Failure {
            print("PROOF_STOP \(e.check)")
            exit(1)
        } catch {
            print("PROOF_STOP unexpected fixture error")
            exit(1)
        }
    }

    @MainActor static func run() async throws {
        let args = CommandLine.arguments
        try checked(args.count == 4, "argument count")
        let mode = args[1]
        let directory = URL(filePath: args[2], directoryHint: .isDirectory)
        let root = "http://127.0.0.1:\(args[3])"
        func url(_ path: String) -> URL { URL(string: root + path)! }
        let fallbackURL = url("/fallback?cover=teal")
        let otherURL = url("/other?cover=orange")
        let missingURL = url("/absent?cover=none")
        let wrongKeyURL = url("/fallback?cover=not-teal")
        let redirectAliases = [url("/fallback?cover=short"), url("/fallback?cover=no-store")]
        let partialURL = url("/partial")
        let brokenURL = url("/broken")
        let noStoreURL = url("/no-store")
        let disk = URLCache(memoryCapacity: 0, diskCapacity: 200 * 1024 * 1024, directory: directory)
        let primary = URLSession(configuration: config(offline: ["write", "redirect-before", "offline"].contains(mode)))
        let cache = BulletproofImageCache(diskCache: disk, primarySession: primary,
                                         fallbackConfiguration: { config(offline: mode == "offline") })
        defer { primary.finishTasksAndInvalidate() }
        if mode == "write" {
            let row = rowLoader(cache)
            await row.resolve([fallbackURL, otherURL])
            let episode = row.image
            let other = cache.memoryCachedImage(for: otherURL)
            try checked(episode?.dimensions == [41,23] && other?.dimensions == [17,37],
                        "testFallbackWritesEligibleArtToExistingDisk")
            try checked(BlockedTransport.attempts == 2, "primary was not forced to fail once per image")
            try checked(cache.isImageCached(url: fallbackURL) && cache.isImageCached(url: otherURL),
                        "no canonical entries after fallback")
            // URLCache commits to its disk database asynchronously. Do not exit the writer
            // until it reports a disk write. The reader must still prove survival independently.
            let deadline = ContinuousClock.now + .seconds(2)
            while disk.currentDiskUsage == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
            }
            try checked(disk.currentDiskUsage > 0, "URLCache did not write to disk within 2 seconds")
            print("PASS testFallbackWritesEligibleArtToExistingDisk primary blocked=2; two distinct images; disk usage=\(disk.currentDiskUsage)")
        } else if mode == "normal" {
            let good = await cache.loadImage(from: url("/normal"))
            let noStore = await cache.loadImage(from: noStoreURL)
            try checked(good?.dimensions == [41,23] && noStore?.dimensions == [17,37], "valid primary/no-store decode")
            for source in [partialURL, brokenURL, missingURL] {
                let image = await cache.loadImage(from: source)
                try checked(image == nil, "invalid response decoded: " + source.lastPathComponent)
            }
            try checked(disk.cachedResponse(for: .init(url: url("/normal"))) != nil &&
                        disk.cachedResponse(for: .init(url: noStoreURL)) == nil &&
                        [partialURL, brokenURL, missingURL].allSatisfy { disk.cachedResponse(for: .init(url: $0)) == nil },
                        "ineligible result retained or eligible primary missing")
            print("PASS testAcceptsCompletePrimaryAndRejectsPartialCorruptAbsentAndNoStoreForDisk")
            for path in ["/old-date", "/aged", "/ambiguous-age", "/ambiguous-expiry", "/future-date",
                         "/missing-date", "/ambiguous-date", "/malformed-expires"] {
                let source = url(path)
                let image = await cache.loadImage(from: source)
                try checked(image?.dimensions == [41,23] &&
                            disk.cachedResponse(for: .init(url: source)) == nil,
                            "freshness promoted or discarded a valid image: " + path)
            }
            let aged = url("/fresh-aged")
            let agedImage = await cache.loadImage(from: aged)
            let stored = disk.cachedResponse(for: .init(url: aged))
            let deadline = stored?.userInfo?["artworkOriginExpiry"] as? Date
            try checked(agedImage?.dimensions == [41,23] &&
                        (deadline?.timeIntervalSinceNow ?? 0) > 480 &&
                        (deadline?.timeIntervalSinceNow ?? 999) <= 500.05,
                        "fresh shared-response Age was reset")
            print("PASS testOldDateAgedAndAmbiguousResponsesDoNotRenewDiskFreshness")

            let variant = url("/variant")
            for (language, dimensions) in [("en", [41,23]), ("fr", [17,37])] {
                let config = config(offline: false)
                config.httpAdditionalHeaders = ["Accept-Language": language]
                let session = URLSession(configuration: config)
                let separateMemory = BulletproofImageCache(diskCache: disk, primarySession: session)
                let image = await separateMemory.loadImage(from: variant)
                session.finishTasksAndInvalidate()
                try checked(image?.dimensions == dimensions && disk.cachedResponse(for: .init(url: variant)) == nil,
                            "unbound variant reused across requests")
            }
            print("PASS testUnboundVaryNeverReusesAnotherVariant")
        } else if ["redirect-before", "redirect-after"].contains(mode) {
            let expected = mode == "redirect-before" ? [41,23] : [17,37]
            try checked([fallbackURL, otherURL].allSatisfy { cache.memoryCachedImage(for: $0) == nil },
                        "redirect phase did not start with fresh memory")
            for alias in redirectAliases {
                let image = await cache.loadImage(from: alias)
                try checked(image?.dimensions == expected && disk.cachedResponse(for: .init(url: alias)) == nil,
                            "redirect rendered wrong target or persisted an alias")
            }
            let direct = await cache.loadImage(from: fallbackURL)
            try checked(direct?.dimensions == [41,23], "redirect contaminated the direct query variant")
            print("PASS testShortAndNoStoreRedirectsNeverCreateDiskAliases \(mode)")
        } else {
            try checked(mode == "offline", "invalid phase")
            try checked([fallbackURL, otherURL].allSatisfy { cache.memoryCachedImage(for: $0) == nil } &&
                        disk.currentMemoryUsage == 0 && BlockedTransport.attempts == 0, "offline process not cold")
            let row = rowLoader(cache)
            await row.resolve([fallbackURL, otherURL])
            let episode = row.image
            let other = cache.memoryCachedImage(for: otherURL)
            let freshAged = await cache.loadImage(from: url("/fresh-aged"))
            try checked(episode?.dimensions == [41,23] && other?.dimensions == [17,37]
                        && freshAged?.dimensions == [41,23] && BlockedTransport.attempts == 0, "testNewOfflineProcessRestoresCorrectArtWithoutNetwork")
            print("PASS testNewOfflineProcessRestoresCorrectArtWithoutNetwork; 41x23, 17x37 and still-fresh aged response; transport attempts=0")
            try checked(!cache.isImageCached(url: wrongKeyURL) && !cache.isImageCached(url: missingURL)
                        && redirectAliases.allSatisfy { !cache.isImageCached(url: $0) },
                        "query identity aliased or redirected/no-art entry was retained")
            let wrong = await cache.loadImage(from: wrongKeyURL)
            let none = await cache.loadImage(from: missingURL)
            try checked(wrong == nil && none == nil && BlockedTransport.attempts == 12,
                        "no-art/wrong-key controls not neutral or retry budget changed")
            print("PASS testDifferentQueryAndMissingArtNeverShowCachedCover; nil for both; transport blocked at source")
            try await rowControls(episode: try require(episode), show: try require(other),
                                  a: fallbackURL, b: otherURL, missing: missingURL)
        }
    }
}

@MainActor
private extension QueueArtworkDiskProof {
    static func rowLoader(_ cache: BulletproofImageCache) -> EpisodeArtworkLoader {
        EpisodeArtworkLoader(load: { await cache.loadImage(from: $0) }, cached: { cache.memoryCachedImage(for: $0) })
    }

    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(check: "missing synthetic cover") }
        return value
    }

    static func rowControls(episode: UIImage, show: UIImage, a: URL, b: URL, missing: URL) async throws {
        let reused = RowFixtureGate()
        reused.answers = [a: episode, b: show]
        reused.gated = [a]
        let row = reused.make()
        let old = Task { await row.resolve([a]) }
        try await reused.waitForRequest(a)
        await row.resolve([b])
        reused.release(a)
        await old.value
        try checked(row.displayImage(for: [b]) === show && row.displayImage(for: [a]) == nil,
                    "late A overwrote B")
        let canceled = RowFixtureGate()
        canceled.answers = [a: episode]
        canceled.gated = [a]
        let canceledRow = canceled.make()
        let task = Task { await canceledRow.resolve([a]) }
        try await canceled.waitForRequest(a)
        task.cancel()
        canceled.release(a)
        await task.value
        try checked(canceledRow.displayImage(for: [a]) == nil, "canceled result drew A")
        print("PASS testReusedOrCanceledRowNeverPublishesDelayedA")

        let ranks = RowFixtureGate()
        ranks.answers = [a: episode, b: show]
        ranks.gated = [b]
        let rankingRow = ranks.make()
        let ranking = Task { await rankingRow.resolve([a,b]) }
        try await ranks.waitForRequest(b)
        let deadline = ContinuousClock.now + .seconds(2)
        while rankingRow.image == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try checked(rankingRow.image === episode, "episode did not appear before delayed show")
        ranks.release(b)
        await ranking.value
        try checked(rankingRow.image === episode, "late show overwrote episode")
        print("PASS testLateShowDoesNotOverwriteEpisodeArt")

        let fixture = RowFixtureGate()
        fixture.answers = [b: show]
        let fallback = fixture.make()
        await fallback.resolve(EpisodeArtworkLoader.candidates(episode: nil, show: b))
        try checked(fallback.image === show, "owner-only fallback unavailable")
        await fallback.resolve([])
        try checked(fallback.image == nil, "no-art row not neutral")
        let transient = fixture.make()
        await transient.resolve([missing])
        fixture.answers[missing] = episode
        await transient.resolve([missing])
        try checked(transient.image == nil && fixture.requests[missing] == 1, "immediate re-entry caused retry")
        fixture.now += .seconds(15)
        try checked(transient.image == nil && fixture.requests[missing] == 1, "stationary row retried itself")
        await transient.resolve([missing])
        try checked(transient.image === episode && fixture.requests[missing] == 2, "cooldown re-entry did not recover")
        print("PASS testOwnerFallbackNoArtAndReentryCooldown")
    }
}

@MainActor
private final class RowFixtureGate {
    var answers: [URL: UIImage] = [:]
    var gated: Set<URL> = []
    var requests: [URL: Int] = [:]
    var now = ContinuousClock.now
    private var pending: [URL: CheckedContinuation<Void, Never>] = [:]

    func make() -> EpisodeArtworkLoader {
        EpisodeArtworkLoader(load: { url in
            self.requests[url, default: 0] += 1
            if self.gated.contains(url) {
                await withCheckedContinuation { self.pending[url] = $0 }
            }
            return self.answers[url]
        }, cached: { _ in nil }, now: { self.now })
    }

    func waitForRequest(_ url: URL) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while pending[url] == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard pending[url] != nil else { throw QueueArtworkDiskProof.Failure(check: "missing gated synthetic request") }
    }

    func release(_ url: URL) {
        gated.remove(url)
        pending.removeValue(forKey: url)?.resume()
    }
}
