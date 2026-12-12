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
    @State private var visibleFrame: CGRect?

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
                .onGeometryChange(for: CGRect?.self) { proxy in
                    guard let bounds = proxy.bounds(of: .scrollView) else { return nil }
                    let local = CGRect(origin: .zero, size: proxy.size)
                    guard bounds.insetBy(dx: -1, dy: -1).contains(local) else { return nil }
                    return proxy.frame(in: .global)
                } action: { frame in
                    visibleFrame = frame
                    handoff.updateSource(episodeID: episodeID, owner: anchorOwner, image: image, frame: frame)
                }
                .onChange(of: image.map(ObjectIdentifier.init)) { _, _ in
                    handoff.updateSource(episodeID: episodeID, owner: anchorOwner, image: image, frame: visibleFrame)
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

    private(set) var image: UIImage?
    @ObservationIgnored private var candidates: [URL] = []
    /// The position in `candidates` of the image on screen; nil while the slot is empty.
    @ObservationIgnored private var shownRank: Int?
    /// URLs that already failed for this row, so scrolling it back into view doesn't retry them.
    @ObservationIgnored private var failed: Set<URL> = []
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let cached: Cached

    init(
        load: @escaping Load = { await BulletproofImageCache.shared.loadImage(from: $0) },
        cached: @escaping Cached = { BulletproofImageCache.shared.memoryCachedImage(for: $0) }
    ) {
        self.load = load
        self.cached = cached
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
        if newCandidates != candidates {
            candidates = newCandidates
            failed = []
            shownRank = nil
            image = nil
            for (rank, url) in newCandidates.enumerated() {
                if let cachedImage = cached(url) {
                    image = cachedImage
                    shownRank = rank
                    break
                }
            }
        }
        let load = self.load
        let ceiling = shownRank ?? newCandidates.count
        await withTaskGroup(of: (Int, URL, UIImage?).self) { group in
            for (rank, url) in newCandidates.enumerated() where rank < ceiling && !failed.contains(url) {
                group.addTask { await (rank, url, load(url)) }
            }
            for await (rank, url, loaded) in group {
                guard !Task.isCancelled, candidates == newCandidates else {
                    group.cancelAll()
                    return
                }
                guard let loaded else {
                    failed.insert(url)
                    continue
                }
                if rank < (shownRank ?? Int.max) {
                    shownRank = rank
                    image = loaded
                }
            }
        }
    }
}
