import JimmyKit
import SwiftUI
import UIKit

/// The tab bar's bottom accessory. Inline: art, title, play. Expanded adds time left and skip
/// forward. Tapping the art or title opens Now Playing. At accessibility text sizes skip forward goes, so
/// the title keeps room, and text stops growing at the first accessibility size to fit the bar.
struct NativeMiniPlayerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var appModel
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    @Environment(QueueArtworkHandoff.self) private var queueArtworkHandoff: QueueArtworkHandoff?
    @ScaledMetric(relativeTo: .subheadline) private var playSize: CGFloat = 15
    /// Owned by `AppShell`, outside the accessory: a view's own `@State` loader in here receives
    /// its image, but the accessory never redraws for it.
    let artwork: MiniPlayerArtwork
    let onTap: () -> Void

    var body: some View {
        if let playback = appModel.playback, let episode = playback.currentEpisode {
            let isExpanded = placement == .expanded
            let followedShowURL = appModel.podcasts.first { $0.id == episode.podcastID }?.artworkURL
            // A followed show's cover as observed live; otherwise the stored owner's, so a show kept
            // only for Queue has one too.
            let showURL = followedShowURL ?? artwork.ownerArtworkURL(for: episode.id)
            let reference = QueueArtworkHandoff.AccessoryReference(
                episodeID: episode.id, title: episode.title, url: episode.artworkURL ?? showURL, showURL: showURL
            )
            let candidates = EpisodeArtworkLoader.candidates(episode: episode.artworkURL, show: showURL)
            let presentation = queueArtworkHandoff?.accessoryPresentation(for: reference)
                ?? QueueArtworkHandoff.AccessoryPresentation(reference: reference, image: nil)
            // Read on every pass, even while a captured bitmap is drawn, so a late cover still redraws the slot.
            let liveImage = artwork.image(for: candidates)
            HStack(spacing: JimmyDesign.Spacing.md) {
                Button(action: onTap) {
                    HStack(spacing: JimmyDesign.Spacing.md) {
                        artworkSlot(presentation, live: (candidates, liveImage), side: isExpanded ? 36 : 28)
                            .modifier(PlayerCoverLight(expanded: false, playing: playback.isPlaying))
                            .scaleEffect(reduceMotion || playback.isPlaying ? 1 : 0.9)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: playback.isPlaying)
                            .onChange(of: reference, initial: true) { _, reference in
                                queueArtworkHandoff?.updateAccessoryReference(reference)
                            }
                            // Asked again when the followed cover changes, unfollowing included, so an
                            // older stored answer never comes back.
                            .task(id: [episode.id.uuidString, followedShowURL?.absoluteString ?? ""]) {
                                await artwork.lookUpOwner(of: episode.id) { await appModel.ownerArtworkURL(for: $0) }
                            }
                            .task(id: ArtworkTask(candidates: candidates, isActive: scenePhase == .active)) {
                                guard scenePhase == .active else { return }
                                await artwork.loader.keepResolving(candidates)
                            }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                queueArtworkHandoff?.updateDestination(frame)
                            }
                            .onDisappear { queueArtworkHandoff?.updateDestination(nil) }
                        VStack(alignment: .leading, spacing: 0) {
                            Group {
                                if reduceMotion {
                                    Text(presentation.reference.title).lineLimit(1)
                                } else {
                                    ScrollingEpisodeTitle(title: presentation.reference.title, edgeFade: 6)
                                        .id(presentation.reference.title)
                                }
                            }
                            .font(.jimmy(.subheadline, weight: .semibold))
                            if isExpanded, let timeLeft = timeLeft(playback) {
                                HStack(spacing: JimmyDesign.Spacing.sm) {
                                    Text(timeLeft)
                                        .font(.jimmy(.caption))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .foregroundStyle(.secondary)
                                        .layoutPriority(1)
                                    if !dynamicTypeSize.isAccessibilitySize {
                                        progressLine(playback)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Now Playing")
                .accessibilityIdentifier("now-playing.open")

                // No spacing: the 44 pt targets already keep the glyphs apart.
                HStack(spacing: 0) {
                    Button {
                        Task { await playback.togglePlayPause() }
                    } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: min(playSize, 21), weight: .semibold))
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .offset(x: playback.isPlaying ? 0 : 1)
                            .frame(width: 34, height: 34)
                            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                            .background(colorScheme == .dark ? Color.white : Color.black, in: Circle())
                            .hitTarget()
                    }
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

                    if isExpanded && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            Task { await playback.skipForward() }
                        } label: {
                            Image(systemName: "goforward.\(Int(playback.skipForwardInterval))")
                                .font(.jimmy(.title3))
                                .hitTarget()
                        }
                        .accessibilityLabel("Skip Forward")
                    }
                }
                .buttonStyle(BounceButtonStyle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) {
                if !isExpanded || dynamicTypeSize.isAccessibilitySize {
                    progressLine(playback).frame(height: 2)
                }
            }
            .padding(.leading, JimmyDesign.Spacing.lg)
            // The skip target's own inset makes up the rest of the trailing margin.
            .padding(.trailing, JimmyDesign.Spacing.xs)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .nowPlayingZoomSource()
            .popoverTip(MiniPlayerTip(), arrowEdge: .bottom)
        }
    }

    @ViewBuilder
    private func progressLine(_ playback: JimmyKit.Playback) -> some View {
        if let duration = playback.duration, duration > 0 {
            let fraction = min(max(playback.position / duration, 0), 1)
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 2)
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 2)
                    Capsule().fill(.primary).frame(width: width * fraction, height: 2)
                    Capsule().fill(.primary)
                        .frame(width: 2)
                        .offset(x: width * fraction)
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: fraction)
            }
            .frame(maxHeight: 10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artworkSlot(_ presentation: QueueArtworkHandoff.AccessoryPresentation,
                             live: (candidates: [URL], image: UIImage?), side: CGFloat) -> some View {
        if let image = presentation.image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
                .accessibilityHidden(true)
                .nowPlayingCoverAnchor(.mini, image: image)
        } else {
            // The live reference falls back to the show's cover when the episode's fails; a held
            // outgoing one keeps the cover last drawn for it.
            let held = EpisodeArtworkLoader.candidates(episode: presentation.reference.url,
                                                       show: presentation.reference.showURL)
            let image = held == live.candidates ? live.image : artwork.image(for: held)
            ZStack {
                JimmyDesign.Palette.fieldFill
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
            .accessibilityHidden(true)
            .nowPlayingCoverAnchor(.mini, image: image)
        }
    }

    /// "38 min left", once the length is known.
    private func timeLeft(_ playback: JimmyKit.Playback) -> String? {
        guard let duration = playback.duration, duration > 0 else { return nil }
        return "\(QueueTimeFormat.duration(max(duration - playback.position, 0))) left"
    }
}

/// The mini player's cover: one loader for whichever episode is in the player, and that episode's
/// stored owner cover, each answer kept with the episode it was looked up for.
@MainActor
@Observable
final class MiniPlayerArtwork {
    let loader: EpisodeArtworkLoader
    private var owner: (episodeID: UUID, url: URL?)?
    /// The covers last drawn for the live and the previous candidates, so a cover held through the
    /// Queue handoff stays drawn after the loader has moved on and memory was cleared.
    @ObservationIgnored private var drawn: [(candidates: [URL], image: UIImage)] = []

    init(loader: EpisodeArtworkLoader = EpisodeArtworkLoader()) {
        self.loader = loader
    }

    /// The loader's image for `candidates`, else the one last drawn for them. For candidates the
    /// loader has moved past, the drawn cover wins over whatever memory still holds, so a held
    /// episode cover never turns into its show's.
    func image(for candidates: [URL]) -> UIImage? {
        _ = loader.image // observed on every pass, so a late load or a reset redraws the slot
        let kept = drawn.last { $0.candidates == candidates }?.image
        if let kept, !loader.holds(candidates) { return kept }
        guard let image = loader.displayImage(for: candidates) else { return kept }
        if drawn.last?.candidates != candidates || drawn.last?.image !== image {
            drawn = Array((drawn.filter { $0.candidates != candidates } + [(candidates, image)]).suffix(2))
        }
        return image
    }

    /// Only an answer for this same episode counts: after A → B → A, B's late answer never shows on A.
    func ownerArtworkURL(for episodeID: UUID) -> URL? {
        guard let owner, owner.episodeID == episodeID else { return nil }
        return owner.url
    }

    func lookUpOwner(of episodeID: UUID, _ lookUp: (UUID) async -> URL?) async {
        let url = await lookUp(episodeID)
        guard !Task.isCancelled else { return }
        owner = (episodeID, url)
    }
}
