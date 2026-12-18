import SwiftUI
import UIKit

/// Square episode artwork: the episode's own cover, else the show's, else a neutral slot. The slot
/// is a fixed size, so a late or failed image never changes the row's height.
struct EpisodeArtwork: View {
    let episodeArtworkURL: URL?
    let podcastArtworkURL: URL?
    let size: CGFloat

    var queueEpisodeID: UUID? = nil

    @Environment(QueueArtworkHandoff.self) private var queueArtworkHandoff: QueueArtworkHandoff?
    @State private var loader = EpisodeArtworkLoader()
    @State private var anchorOwner = UUID()
    @State private var artworkFrame: CGRect?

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
        .task(id: candidates) {
            await loader.resolve(candidates)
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

/// Resolves a row's artwork from an ordered list of candidate URLs through the shared image cache.
/// A candidate that fails moves on to the next one; a failure never clears an image already shown;
/// and a result that arrives after the row moved to other candidates is dropped.
@MainActor
@Observable
final class EpisodeArtworkLoader {
    typealias Load = @MainActor @Sendable (URL) async -> UIImage?
    typealias Cached = @MainActor (URL) -> UIImage?
    typealias Now = @MainActor () -> ContinuousClock.Instant

    private(set) var image: UIImage?
    @ObservationIgnored private var candidates: [URL] = []
    @ObservationIgnored private var candidateGeneration = 0
    /// The position in `candidates` of the image on screen; nil while the slot is empty.
    @ObservationIgnored private var shownRank: Int?
    /// Suppress repeated failures on quick re-entry, but let the same URL recover later.
    @ObservationIgnored private var retryAfter: [URL: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let cached: Cached
    @ObservationIgnored private let now: Now

    init(
        load: @escaping Load = { await BulletproofImageCache.shared.loadImage(from: $0) },
        cached: @escaping Cached = { BulletproofImageCache.shared.memoryCachedImage(for: $0) },
        now: @escaping Now = { ContinuousClock.now }
    ) {
        self.load = load
        self.cached = cached
        self.now = now
    }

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
        if candidates == self.candidates, let image { return image }
        return candidates.lazy.compactMap { self.cached($0) }.first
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
                    retryAfter[url] = now() + .seconds(15)
                    continue
                }
                retryAfter[url] = nil
                if rank < (shownRank ?? Int.max) {
                    shownRank = rank
                    image = loaded
                }
            }
        }
    }
}
