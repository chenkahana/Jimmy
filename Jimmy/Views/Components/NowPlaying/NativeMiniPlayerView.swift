import JimmyKit
import SwiftUI
import UIKit

/// The tab bar's bottom accessory. Inline: art, title, play. Expanded adds time left and skip
/// forward. Tapping the art or title opens Now Playing. At accessibility text sizes skip forward goes, so
/// the title keeps room, and text stops growing at the first accessibility size to fit the bar.
struct NativeMiniPlayerView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Environment(QueueArtworkHandoff.self) private var queueArtworkHandoff: QueueArtworkHandoff?
    let onTap: () -> Void

    private struct ArtworkReference: Equatable {
        let episodeID: UUID
        let url: URL?
    }

    var body: some View {
        if let playback = appModel.playback, let episode = playback.currentEpisode {
            let isExpanded = placement == .expanded
            let reference = ArtworkReference(episodeID: episode.id, url: episode.artworkURL ?? showArtworkURL(for: episode))
            HStack(spacing: JimmyDesign.Spacing.md) {
                Button(action: onTap) {
                    HStack(spacing: JimmyDesign.Spacing.md) {
                        artworkSlot(reference, side: isExpanded ? 36 : 28)
                            .onChange(of: reference, initial: true) { _, reference in
                                queueArtworkHandoff?.updateAccessoryArtwork(episodeID: reference.episodeID, url: reference.url)
                            }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                queueArtworkHandoff?.updateDestination(frame)
                            }
                            .onDisappear { queueArtworkHandoff?.updateDestination(nil) }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(episode.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if isExpanded, let timeLeft = timeLeft(playback) {
                                Text(timeLeft)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Now Playing")

                // No spacing: the 44 pt targets already keep the glyphs apart.
                HStack(spacing: 0) {
                    Button {
                        Task { await playback.togglePlayPause() }
                    } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .hitTarget()
                    }
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

                    if isExpanded && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            Task { await playback.skipForward() }
                        } label: {
                            Image(systemName: "goforward.\(Int(playback.skipForwardInterval))")
                                .font(.title3)
                                .hitTarget()
                        }
                        .accessibilityLabel("Skip Forward")
                    }
                }
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) { progressLine(playback) }
            .padding(.leading, JimmyDesign.Spacing.lg)
            // The skip target's own inset makes up the rest of the trailing margin.
            .padding(.trailing, JimmyDesign.Spacing.xs)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .popoverTip(MiniPlayerTip(), arrowEdge: .bottom)
        }
    }

    /// A thin line along the bottom of the bar: how far into the episode. Hidden until the length is known.
    @ViewBuilder
    private func progressLine(_ playback: JimmyKit.Playback) -> some View {
        if let duration = playback.duration, duration > 0 {
            let fraction = min(max(playback.position / duration, 0), 1)
            GeometryReader { proxy in
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * fraction, height: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .frame(height: 2)
            .padding(.trailing, JimmyDesign.Spacing.sm)
            .background(alignment: .bottom) {
                Capsule().fill(.quaternary).frame(height: 2).padding(.trailing, JimmyDesign.Spacing.sm)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artworkSlot(_ reference: ArtworkReference, side: CGFloat) -> some View {
        let cover = displayedCover(for: reference)
        if let image = cover.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
                .accessibilityHidden(true)
        } else {
            // Keep the already-rendered loader and URL while holding the outgoing
            // cover. A skipped or cancelled handoff uses the new URL's own loader.
            artwork(cover.url, side: side)
        }
    }

    private func displayedCover(for reference: ArtworkReference) -> (image: UIImage?, url: URL?) {
        switch queueArtworkHandoff?.accessoryArtwork(for: reference.episodeID) ?? .live {
        case .landed(let image): (image, nil)
        case .outgoing(let url, let image): (image, url)
        case .live: (nil, reference.url)
        }
    }

    private func artwork(_ url: URL?, side: CGFloat) -> some View {
        BulletproofAsyncImage(url: url) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            Color(.secondarySystemFill)
        }
        .id(url)
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
        .accessibilityHidden(true)
    }

    private func showArtworkURL(for episode: JimmyKit.Episode) -> URL? {
        appModel.podcasts.first { $0.id == episode.podcastID }?.artworkURL
    }

    /// "38 min left", once the length is known.
    private func timeLeft(_ playback: JimmyKit.Playback) -> String? {
        guard let duration = playback.duration, duration > 0 else { return nil }
        return "\(QueueTimeFormat.duration(max(duration - playback.position, 0))) left"
    }
}
