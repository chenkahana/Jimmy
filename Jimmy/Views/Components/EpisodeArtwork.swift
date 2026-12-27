import SwiftUI
import UIKit

/// Square episode artwork: the episode's own cover, else the show's, else a neutral slot. The slot
/// is a fixed size, so a late or failed image never changes the row's height.
struct EpisodeArtwork: View {
    let episodeArtworkURL: URL?
    let podcastArtworkURL: URL?
    let size: CGFloat

    var queueEpisodeID: UUID?

    @Environment(QueueArtworkHandoff.self) private var queueArtworkHandoff: QueueArtworkHandoff?
    @Environment(\.scenePhase) private var scenePhase
    @State private var loader: EpisodeArtworkLoader
    @State private var anchorOwner = UUID()
    @State private var artworkFrame: CGRect?

    init(episodeArtworkURL: URL?, podcastArtworkURL: URL?, size: CGFloat, queueEpisodeID: UUID? = nil) {
        self.episodeArtworkURL = episodeArtworkURL
        self.podcastArtworkURL = podcastArtworkURL
        self.size = size
        self.queueEpisodeID = queueEpisodeID
        _loader = State(initialValue: EpisodeArtworkLoader(size: CoverSize(points: size)))
    }

    private var candidates: [URL] {
        EpisodeArtworkLoader.candidates(episode: episodeArtworkURL, show: podcastArtworkURL)
    }

    var body: some View {
        let image = loader.displayImage(for: candidates)
        let artwork = ZStack {
            JimmyDesign.Palette.fieldFill
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .motionGated(.easeOut(duration: 0.2), value: image.map(ObjectIdentifier.init))
        // Only while the app is in front: a row kept alive behind background audio asks for nothing.
        .task(id: ArtworkTask(candidates: candidates, isActive: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            await loader.keepResolving(candidates)
        }
        .accessibilityHidden(true)

        if let episodeID = queueEpisodeID, let handoff = queueArtworkHandoff {
            artwork
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    artworkFrame = frame
                    handoff.updateSource(episodeID: episodeID, owner: anchorOwner, image: image, frame: frame)
                }
                .onChange(of: image.map(ObjectIdentifier.init)) { _, _ in
                    handoff.updateSource(episodeID: episodeID, owner: anchorOwner, image: image, frame: artworkFrame)
                }
                .onDisappear {
                    handoff.updateSource(episodeID: episodeID, owner: anchorOwner, image: nil, frame: nil)
                }
        } else {
            artwork
        }
    }
}

/// What an artwork view's loading task restarts on.
struct ArtworkTask: Equatable {
    let candidates: [URL]
    let isActive: Bool
}

/// Resolves a row's artwork from an ordered list of candidate URLs through the shared image cache.
/// A candidate that fails moves on to the next one; a failure never clears an image already shown;
/// and a result that arrives after the row moved to other candidates is dropped.
@MainActor
@Observable
final class EpisodeArtworkLoader {
    typealias Load = @MainActor @Sendable (URL) async -> UIImage?
    typealias Cached = @MainActor (URL) -> UIImage?
    typealias Now = @MainActor () -> ContinuousClock.Instant
    typealias Sleep = @MainActor (Duration) async throws -> Void

    private(set) var image: UIImage?
    @ObservationIgnored private var candidates: [URL] = []
    @ObservationIgnored private var candidateGeneration = 0
    /// The position in `candidates` of the image on screen; nil while the slot is empty.
    @ObservationIgnored private var shownRank: Int?
    /// Suppress repeated failures on quick re-entry, but let the same URL recover later.
    @ObservationIgnored private var retryAfter: [URL: ContinuousClock.Instant] = [:]
    /// Failures in a row per URL, so a cover that keeps failing is asked for less and less often.
    @ObservationIgnored private var failures: [URL: Int] = [:]
    @ObservationIgnored private let load: Load
    /// Sharp enough to stop there.
    @ObservationIgnored private let cached: Cached
    /// Good enough to show until that one is ready.
    @ObservationIgnored private let standIn: Cached
    @ObservationIgnored private let now: Now
    @ObservationIgnored private let sleep: Sleep

    convenience init(size: CoverSize = .full) {
        self.init(load: { await BulletproofImageCache.shared.loadImage(from: $0, size: size) },
                  cached: { BulletproofImageCache.shared.memoryCachedImage(for: $0, size: size) },
                  standIn: { BulletproofImageCache.shared.memoryCachedImage(for: $0) })
    }

    init(
        load: @escaping Load,
        cached: @escaping Cached,
        standIn: Cached? = nil,
        now: @escaping Now = { ContinuousClock.now },
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.load = load
        self.cached = cached
        self.standIn = standIn ?? cached
        self.now = now
        self.sleep = sleep
    }

    /// Whether these are the candidates this loader resolves now.
    func holds(_ candidates: [URL]) -> Bool { candidates == self.candidates }

    /// Episode art first, then show art, without duplicates.
    nonisolated static func candidates(episode: URL?, show: URL?) -> [URL] {
        var urls: [URL] = []
        for url in [episode, show].compactMap({ $0 }) where !urls.contains(url) {
            urls.append(url)
        }
        return urls
    }

    /// What to draw right now: the resolved image for these candidates, or the best one already in
    /// memory, so a reused row never shows the previous episode's cover.
    func displayImage(for candidates: [URL]) -> UIImage? {
        let loaded = image // read on every pass, so a cover that loads after the first draw redraws the row
        if candidates == self.candidates, let loaded { return loaded }
        return candidates.lazy.compactMap { self.standIn($0) }.first
    }

    /// Loads every candidate at once. A later candidate (the show's cover) can stand in while an
    /// earlier one (the episode's) is still loading, but never replaces it.
    /// Only candidates ranked above the image on screen are tried, so a row scrolled back into view
    /// keeps its episode cover instead of dropping to the show's.
    func resolve(_ newCandidates: [URL]) async {
        guard !Task.isCancelled else { return }
        if newCandidates != candidates {
            candidateGeneration &+= 1
            candidates = newCandidates
            retryAfter = [:]
            failures = [:]
            shownRank = nil
            image = nil
        }
        // Another view may have filled the shared cache since this row last tried.
        for (rank, url) in newCandidates.enumerated() where rank < (shownRank ?? newCandidates.count) {
            if let cachedImage = cached(url) {
                image = cachedImage
                shownRank = rank
                retryAfter[url] = nil
                break
            }
        }
        let load = self.load
        let ceiling = shownRank ?? newCandidates.count
        let time = now()
        let generation = candidateGeneration
        await withTaskGroup(of: (Int, URL, UIImage?).self) { group in
            for (rank, url) in newCandidates.enumerated()
            where rank < ceiling && (retryAfter[url].map { $0 <= time } ?? true) {
                group.addTask { await (rank, url, load(url)) }
            }
            for await (rank, url, loaded) in group {
                guard !Task.isCancelled, candidateGeneration == generation else {
                    group.cancelAll()
                    return
                }
                guard let loaded else {
                    failures[url, default: 0] += 1
                    retryAfter[url] = now() + Self.retryDelay(afterFailures: failures[url] ?? 1)
                    continue
                }
                retryAfter[url] = nil
                failures[url] = nil
                if rank < (shownRank ?? Int.max) {
                    shownRank = rank
                    image = loaded
                }
            }
        }
    }

    /// `resolve`, then, for as long as the caller's task lives (the view is on screen), tries again
    /// each failed candidate ranked above the image shown once its cooldown ends. A cover that
    /// recovers while its row stays visible then appears without the row leaving the screen.
    func keepResolving(_ newCandidates: [URL]) async {
        await resolve(newCandidates)
        while !Task.isCancelled, newCandidates == candidates {
            let pending = newCandidates.prefix(shownRank ?? newCandidates.count).compactMap { retryAfter[$0] }
            guard let next = pending.min() else { return }
            do { try await sleep(max(next - now(), .zero)) } catch { return }
            guard !Task.isCancelled, newCandidates == candidates else { return }
            await resolve(newCandidates)
        }
    }

    /// 15 s after the first failure, doubling with each one after it, up to 4 minutes.
    nonisolated static func retryDelay(afterFailures count: Int) -> Duration {
        .seconds(15 * (1 << min(max(count - 1, 0), 4)))
    }
}
