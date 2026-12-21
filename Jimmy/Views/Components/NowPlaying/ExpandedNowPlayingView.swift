//
//  ExpandedNowPlayingView.swift
//  Jimmy
//
//  The full-screen player: artwork lit by its own color, the scrubber, flat transport glyphs with Play the
//  largest, and speed, sleep and chapters in one bottom panel.
//

import SwiftUI
import AVKit
import UIKit
import JimmyKit

struct ExpandedNowPlayingView: View {
    @StateObject private var viewModel = CurrentPlayViewModel.shared
    @ObservedObject private var settings = SettingsViewModel.shared
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.jimmyTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .title) private var skipGlyph: CGFloat = 28
    @ScaledMetric(relativeTo: .title) private var playGlyph: CGFloat = 32

    /// The artwork's color when it is legible; `nil` falls back to the system background.
    @State private var sample: ArtworkContrast?
    /// The episode's cover, else the show's when the episode's fails: one image for the cover, its glow and
    /// the backdrop sample.
    @State private var coverLoader = EpisodeArtworkLoader()
    @State private var panel: Panel?
    @State private var chapters: [JimmyKit.Chapter] = []
    /// The scrubber's position while it is being dragged.
    @State private var scrubPosition: TimeInterval?
    @State private var scrubsEnded = 0
    /// Counts skips, so each one bounces its glyph and ticks once.
    @State private var skipsBack = 0
    @State private var skipsForward = 0
    /// The space the player is given, measured on its root so a change of layout never feeds back into it.
    @State private var playerSize: CGSize = .zero
    /// The cover's frame in the player, which the dark backdrop's wash is centered on.
    @State private var artworkFrame: CGRect = .zero
    private let onClose: (() -> Void)?

    private enum Panel { case speed, sleep, chapters }
    private static let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private static let speedRange: ClosedRange<Double> = 0.5...3.0

    // Side by side (the open iPhone Duo): the cover is square, at most 520 pt and at least 240 pt, and the
    // column keeps room for the transport capsule (56 + 72 + 56 pt and its spacing) and the utility row with
    // Chapters and a running sleep timer.
    private static let wideArtwork: ClosedRange<CGFloat> = 240...520
    private static let wideControlsWidth: ClosedRange<CGFloat> = 300...480
    /// The column gets this much before the cover grows, so the episode title, Chapters and a running timer
    /// aren't cramped beside a larger square.
    private static let preferredControlsWidth: CGFloat = 360
    private static let columnGap = JimmyDesign.Spacing.xxl + JimmyDesign.Spacing.lg
    private static let topBarHeight: CGFloat = 44

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            background

            if let episode = viewModel.currentPlayingEpisode {
                let request = backdropRequest(for: episode)
                let image = cover(for: episode)
                playerLayout(for: episode)
                    .accessibilityHidden(panel != nil)
                    .task(id: request) {
                        // Preserve the previous tint while a cover loads. Resolve first; only a
                        // current request with no current cover may clear it.
                        await request.publishAfter(expect: nil, current: currentBackdropInput) {
                            await coverLoader.resolve(request.candidates)
                        } publish: { _ in
                            sample = nil
                        }
                    }
                    .task(id: request.sampleKey(for: image)) {
                        guard let image else { return }
                        await request.publishAfter(expect: image, current: currentBackdropInput) {
                            await ArtworkColorExtractor.dominantColor(of: image)
                        } publish: { color in
                            sample = color.flatMap { ArtworkContrast($0.resolve(in: EnvironmentValues())).usable }
                        }
                    }
                    .task(id: episode.id) {
                        chapters = []
                        let loaded = await appModel.chapters(for: episode.id)
                        guard !Task.isCancelled else { return }
                        chapters = loaded.sorted { $0.start < $1.start }
                    }
            } else {
                ContentUnavailableView {
                    JimmyEmptyStateLabel(title: Text("Nothing Is Playing"), systemImage: "play.circle")
                } description: {
                    Text("Episodes you play appear here.")
                        .font(.jimmy(.subheadline))
                } actions: {
                    Button("Close", action: closePlayer)
                        .buttonStyle(.borderedProminent)
                        .jimmyProminentTint()
                }
                .onAppear { sample = nil }
            }

            if let panel {
                BottomPanel(tint: backdrop, maxHeight: 0.6, onDismiss: { show(nil) }, content: {
                    panelContent(panel)
                })
                .zIndex(1)
            }
        }
        .environment(\.colorScheme, backdrop?.colorScheme ?? colorScheme)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { playerSize = $0 }
        .coordinateSpace(.named(Self.space))
    }

    private static let space = "player"

    /// In dark appearance the cover supplies the light: a near-black base with one soft wash of the cover's
    /// color, centered a little above the artwork and gone before the timeline. Otherwise, and with Reduce
    /// Transparency, a flat backdrop.
    private var washTint: Color? {
        colorScheme == .dark && !reduceTransparency ? sample?.color : nil
    }

    private var baseColor: Color {
        let fallback = theme.palette?.canvasColor ?? Color(.systemBackground)
        return washTint != nil ? fallback : backdrop?.color ?? fallback
    }

    private var background: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(Self.space)).origin
            // The measured box can be wider than the drawn square when the cover is height-limited.
            let side = min(artworkFrame.width, artworkFrame.height)
            ZStack {
                baseColor
                if let washTint, side > 0 {
                    RadialGradient(
                        colors: [washTint.opacity(0.35), washTint.opacity(0)],
                        center: UnitPoint(x: (artworkFrame.midX - origin.x) / max(proxy.size.width, 1),
                                          y: (artworkFrame.midY - side * 0.1 - origin.y) / max(proxy.size.height, 1)),
                        startRadius: 0,
                        endRadius: side * 0.75
                    )
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: sample)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The color behind the player. In dark appearance it is the cover's color dimmed (`subdued`), so a bright
    /// cover doesn't turn the player light; in light appearance it is the cover's color as sampled.
    /// `colorScheme` here is the incoming appearance, read outside the player's own override.
    private var backdrop: ArtworkContrast? {
        colorScheme == .dark ? sample?.subdued : sample
    }

    /// The cover's side and the controls' width when both fit side by side, `nil` when the player stacks. The
    /// column gets its preferred width first; past that the cover grows, and short of it the column gives way
    /// down to its minimum before the cover drops below 240 pt.
    private var wideLayout: (side: CGFloat, controlsWidth: CGFloat)? {
        guard !dynamicTypeSize.isAccessibilitySize else { return nil }
        let width = playerSize.width - 2 * JimmyDesign.Spacing.xl - Self.columnGap
        let height = playerSize.height - Self.topBarHeight - JimmyDesign.Spacing.lg - JimmyDesign.Spacing.sm
        let side = min(Self.wideArtwork.upperBound, height,
                       max(Self.wideArtwork.lowerBound, width - Self.preferredControlsWidth))
        let controls = min(Self.wideControlsWidth.upperBound, width - side)
        guard side >= Self.wideArtwork.lowerBound, controls >= Self.wideControlsWidth.lowerBound else { return nil }
        return (side, controls)
    }

    // MARK: - Player

    @ViewBuilder
    private func playerLayout(for episode: Episode) -> some View {
        if reduceMotion || dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                player(for: episode, includesTopBar: false)
            }
            // A system bar: content scrolling under it fades behind a scroll edge effect, not a flat fill.
            .safeAreaBar(edge: .top, spacing: 0) {
                topBar(for: episode)
                    .padding(.horizontal, JimmyDesign.Spacing.xl)
                    .padding(.vertical, JimmyDesign.Spacing.xs)
            }
        } else {
            player(for: episode)
        }
    }

    private func player(for episode: Episode, includesTopBar: Bool = true) -> some View {
        // One layout that changes axis, so the artwork and its glow keep their identity across a fold. Side by
        // side, the cover and the column are centered as a pair, their centers level.
        let wide = wideLayout
        let layout = wide != nil
            ? AnyLayout(HStackLayout(spacing: Self.columnGap))
            : AnyLayout(VStackLayout(spacing: JimmyDesign.Spacing.lg))
        return VStack(spacing: JimmyDesign.Spacing.lg) {
            // Above the cover, whose glow spreads past its edges and would otherwise wash over Close.
            if includesTopBar { topBar(for: episode).zIndex(1) }
            layout {
                artwork(for: episode, maxSide: wide?.side ?? 400)
                VStack(spacing: JimmyDesign.Spacing.lg) {
                    titleBlock(for: episode)
                    scrubber
                    // Stacked, the transport sits midway between the timeline and the utility row.
                    if wide == nil { Spacer(minLength: 0) }
                    transport
                    if wide == nil { Spacer(minLength: 0) }
                    secondaryControls
                }
                .frame(width: wide?.controlsWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, JimmyDesign.Spacing.xl)
        .padding(.bottom, JimmyDesign.Spacing.sm)
        .foregroundStyle(.primary)
    }

    private func titleBlock(for episode: Episode) -> some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
            Group {
                if reduceMotion || dynamicTypeSize.isAccessibilitySize {
                    Text(episode.title)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollingEpisodeTitle(title: episode.title)
                        .id(episode.title)
                }
            }
            .font(.jimmy(.title, weight: .bold))
            if let show = viewModel.getPodcast(for: episode)?.title {
                showLabel(show, podcastID: episode.podcastID)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The show, quieter than the title; with a chevron it opens the show, like More's Go to Show.
    @ViewBuilder
    private func showLabel(_ show: String, podcastID: UUID?) -> some View {
        let label = Text(show)
            .font(.jimmy(.body))
            .foregroundStyle(secondaryText)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        if appModel.playback?.isStandalone != true, let podcastID {
            Button { go(to: .podcast(podcastID)) } label: {
                HStack(spacing: JimmyDesign.Spacing.xs) {
                    label
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(secondaryText)
                }
                // A 44 pt tall target that doesn't push the title and the timeline apart, or reach into the title.
                .padding(.top, 4)
                .padding(.bottom, 20)
                .contentShape(.rect)
                .padding(.top, -4)
                .padding(.bottom, -20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Go to \(show)")
        } else {
            label
        }
    }

    private func topBar(for episode: Episode) -> some View {
        HStack {
            Button(action: closePlayer) {
                Image(systemName: "chevron.down")
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 22, weight: .semibold) : .title3.weight(.semibold))
                    .hitTarget()
            }
            .accessibilityLabel("Close Now Playing")

            Spacer(minLength: 0)
            if !dynamicTypeSize.isAccessibilitySize {
                let time = scrubPosition ?? appModel.playback?.position ?? 0
                let chapter = chapters.last { $0.start <= time }
                Text(chapter?.title ?? (appModel.playback?.isPlaying == true ? "Now Playing" : "Paused"))
                    .font(.jimmy(.caption, weight: .semibold))
                    .tracking(1.2)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: chapter?.start)
                Spacer(minLength: 0)
            }

            // Preview-only media has no Library episode or Download record.
            if appModel.playback?.isStandalone != true {
                Menu {
                    Section {
                        Button("Go to Episode", systemImage: "info.circle") {
                            go(to: .episode(episode.id))
                        }
                        if let podcastID = episode.podcastID {
                            Button("Go to Show", systemImage: "square.stack") {
                                go(to: .podcast(podcastID))
                            }
                        }
                    }
                    downloadButton(for: episode)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 22, weight: .semibold) : .title3.weight(.semibold))
                        .hitTarget()
                }
                // `Menu` leaves its own unlabeled button in the accessibility tree alongside the
                // label's; replacing the whole representation collapses it to one named stop.
                .accessibilityRepresentation {
                    Button("More") {}
                }
            }
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .padding(.horizontal, -JimmyDesign.Spacing.md)
    }

    @ViewBuilder
    private func downloadButton(for episode: Episode) -> some View {
        switch viewModel.downloadState(for: episode) {
        case .queued, .downloading:
            Button("Cancel Download", systemImage: "xmark") { viewModel.cancelDownload(episode) }
        case .done:
            Button("Remove Download", systemImage: "trash", role: .destructive) { viewModel.deleteDownload(episode) }
        case .failed, nil:
            Button("Download", systemImage: "arrow.down.circle") { viewModel.downloadEpisode(episode) }
        }
    }

    private func artwork(for episode: Episode, maxSide: CGFloat) -> some View {
        let podcastName = viewModel.getPodcast(for: episode)?.title ?? ""
        let image = cover(for: episode)
        let playing = appModel.playback?.isPlaying == true
        return Color(.systemGray5)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipShape(PlayerCoverShape())
            .modifier(PlayerCoverLight(expanded: true, playing: playing))
            .background { artworkGlow(image) }
            .modifier(SpeakingArtwork(playback: appModel.playback))
            .scaleEffect(reduceMotion || playing ? 1 : 0.93)
            .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: playing)
            .frame(maxWidth: maxSide)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { artworkFrame = $0 }
            .layoutPriority(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(podcastName.isEmpty
                ? "Artwork for \(episode.title)"
                : "Artwork for \(episode.title) from \(podcastName)")
            .accessibilityAddTraits(.isImage)
    }

    /// The glow is the cover itself, blurred, pushed in saturation and scaled a little past the edges, behind
    /// the cover. It follows any artwork with no color extraction (craft rule 23). It is one image, blurred once
    /// when the artwork changes; while the episode plays it is a light that grows and brightens with the voices
    /// (`SpeakingArtwork`).
    /// With Reduce Transparency it is the plain shadow instead.
    @ViewBuilder
    private func artworkGlow(_ image: UIImage?) -> some View {
        if reduceTransparency {
            PlayerCoverShape()
                .fill(Color.black)
                .shadow(color: JimmyDesign.Shadow.artworkColor, radius: JimmyDesign.Shadow.artworkRadius,
                        x: 0, y: JimmyDesign.Shadow.artworkY)
        } else if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .clipShape(PlayerCoverShape())
                .saturation(JimmyDesign.ArtworkGlow.saturation)
                .blur(radius: JimmyDesign.ArtworkGlow.blur)
                .scaleEffect(JimmyDesign.ArtworkGlow.scale)
                .modifier(SpeakingGlow())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // A paused SwiftUI Slider can emit value changes without forwarding the matching
    // editing-end callback. A simultaneous release commits the last reported native value.
    private var scrubber: some View {
        let duration = appModel.playback?.duration ?? 0
        let position = scrubPosition ?? appModel.playback?.position ?? 0
        return VStack(spacing: 0) {
            PlaybackSeekSlider(
                position: position,
                duration: max(duration, 1),
                spokenValue: "\(formatTime(position)) of \(formatTime(duration))",
                onPreview: { scrubPosition = $0 },
                onCommit: { target in
                    viewModel.seek(to: target)
                    scrubPosition = nil
                    scrubsEnded += 1
                },
                onCancel: { scrubPosition = nil },
                onIncrement: { viewModel.skipForward() },
                onDecrement: { viewModel.skipBackward() }
            )
            // A 44 pt touch target; a hosted UIKit view only gets touches inside its laid-out frame.
            .frame(height: JimmyDesign.minHit)
            .overlay {
                EpisodeRuler(position: position, duration: duration, starts: chapters.map(\.start),
                             dragging: scrubPosition != nil)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .sensoryFeedback(.selection, trigger: scrubsEnded)

            // While scrubbing, the times grow and go full strength so the target reads under the finger. Their
            // larger height is always reserved, so the transport below never jumps.
            ZStack {
                Text(verbatim: "0").font(.jimmy(.subheadline, weight: .semibold)).hidden()
                HStack {
                    Text(formatTime(position))
                    Spacer()
                    Text("\u{2212}\(formatTime(duration - position))")
                }
                .font(scrubPosition == nil ? .jimmy(.caption) : .jimmy(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(scrubPosition == nil ? AnyShapeStyle(secondaryText) : AnyShapeStyle(.primary))
            }
            .accessibilityHidden(true)
        }
    }

    private var transport: some View {
        let back = Int(settings.skipBackwardDuration)
        let forward = Int(settings.skipForwardDuration)
        let isPlaying = appModel.playback?.isPlaying ?? false
        let dark = (backdrop?.colorScheme ?? colorScheme) == .dark
        return HStack(spacing: JimmyDesign.Spacing.xxl) {
            Button {
                viewModel.skipBackward()
                skipsBack += 1
            } label: {
                Image(systemName: "gobackward.\(back)")
                    .font(.system(size: min(skipGlyph, 40), weight: .semibold))
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Skip back \(back) seconds")

            Button(action: viewModel.playPauseCurrentEpisode) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: min(playGlyph, 40), weight: .semibold))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .offset(x: isPlaying ? 0 : 2)
                    .frame(width: 76, height: 76)
                    .foregroundStyle(dark ? Color.black : Color.white)
                    .background(dark ? Color.white : Color.black, in: Circle())
                    .shadow(color: .black.opacity(0.16), radius: 9, y: 5)
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            Button {
                viewModel.skipForward()
                skipsForward += 1
            } label: {
                Image(systemName: "goforward.\(forward)")
                    .font(.system(size: min(skipGlyph, 40), weight: .semibold))
                    .frame(width: 56, height: 56)
            }
            .accessibilityLabel("Skip forward \(forward) seconds")
        }
        .buttonStyle(BounceButtonStyle())
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: skipsBack)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: skipsForward)
        .foregroundStyle(.primary)
    }

    private var secondaryControls: some View {
        HStack {
            Button { show(.speed) } label: {
                Text(speedText(settings.playbackSpeed)).hitTarget(alignment: .leading)
            }
            .accessibilityLabel("Playback speed, \(speedText(settings.playbackSpeed))")
            Spacer()
            Button { show(.sleep) } label: {
                Text(sleepLabel).hitTarget()
            }
            .monospacedDigit()
            .accessibilityLabel(isSleepTimerActive ? "Sleep timer, \(sleepLabel)" : "Sleep timer")
            Spacer()
            if !chapters.isEmpty {
                Button { show(.chapters) } label: {
                    Text("Chapters").hitTarget()
                }
                Spacer()
            }
            RoutePickerViewRepresentable()
                .frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")
        }
        .font(.jimmy(.subheadline, weight: .medium))
        .monospacedDigit()
        .buttonStyle(.plain)
        .frame(minHeight: 44)
    }

    // MARK: - Panel

    @ViewBuilder
    private func panelContent(_ panel: Panel) -> some View {
        switch panel {
        case .speed:
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Playback Speed")
                        .font(.jimmy(.headline))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(speedText(settings.playbackSpeed))
                        .font(.jimmy(.title2, weight: .semibold))
                        .monospacedDigit()
                        .accessibilityHidden(true)
                }
                // Steps of 0.05× from 0.5× to 3×, rounded in the binding (no tick marks) so presets and
                // Settings match exactly.
                Slider(value: Binding(
                    get: { settings.playbackSpeed },
                    set: { settings.playbackSpeed = ($0 * 20).rounded() / 20 }
                ), in: Self.speedRange) {
                    Text("Playback Speed")
                } minimumValueLabel: {
                    Text(speedText(Self.speedRange.lowerBound))
                } maximumValueLabel: {
                    Text(speedText(Self.speedRange.upperBound))
                }
                .font(.jimmy(.footnote))
                .accessibilityValue(speedText(settings.playbackSpeed))
                HStack(spacing: JimmyDesign.Spacing.sm) {
                    ForEach(Self.speeds, id: \.self) { speed in
                        Button {
                            settings.playbackSpeed = speed
                        } label: {
                            Text(speedText(speed))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel("Set speed to \(speedText(speed))")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .tint(.primary)
            .sensoryFeedback(.selection, trigger: settings.playbackSpeed)
            .padding(JimmyDesign.Spacing.xl)
        case .sleep:
            SleepTimerView()
                .padding(JimmyDesign.Spacing.xl)
                .sensoryFeedback(trigger: appModel.playback?.sleepTimerMode) { _, mode in
                    mode == nil ? nil : .success
                }
        case .chapters:
            if let episode = viewModel.currentPlayingEpisode {
                NowPlayingChaptersPanel(episodeID: episode.id, duration: appModel.playback?.duration) { start in
                    viewModel.seek(to: start)
                }
                .id(episode.id)
            }
        }
    }

    private func show(_ newPanel: Panel?) {
        withAnimation(BottomPanelStyle.motion(reduceMotion: reduceMotion)) {
            panel = newPanel
        }
    }

    // MARK: - Gestures & Actions

    /// Closes the player and opens `destination` in Library.
    private func go(to destination: ShellDestination) {
        closePlayer()
        ShellStore.shared.navigate(to: destination)
    }

    private func closePlayer() {
        if let onClose {
            onClose()
        } else {
            DispatchQueue.main.async {
                dismiss()
            }
        }
    }

    // MARK: - Helpers

    /// Secondary text stays full strength on a flat artwork color, where a translucent label could miss 4.5:1.
    /// Over the dark base the wash has faded where text sits, so it can be secondary.
    private var secondaryText: HierarchicalShapeStyle {
        backdrop == nil || washTint != nil ? .secondary : .primary
    }

    private func coverCandidates(for episode: Episode) -> [URL] {
        EpisodeArtworkLoader.candidates(episode: episode.artworkURL,
                                        show: viewModel.getPodcast(for: episode)?.artworkURL)
    }

    private func backdropRequest(for episode: Episode) -> NowPlayingBackdropRequest {
        NowPlayingBackdropRequest(episodeID: episode.id, candidates: coverCandidates(for: episode))
    }

    private func currentBackdropInput() -> (NowPlayingBackdropRequest, UIImage?)? {
        guard let current = viewModel.currentPlayingEpisode else { return nil }
        return (backdropRequest(for: current), cover(for: current))
    }

    private func cover(for episode: Episode) -> UIImage? {
        coverLoader.displayImage(for: coverCandidates(for: episode))
    }

    private func speedText(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    private var isSleepTimerActive: Bool {
        appModel.playback?.sleepTimerMode != nil
    }

    private var sleepLabel: String {
        switch appModel.playback?.sleepTimerMode {
        case nil: return "Sleep"
        case .endOfEpisode: return SleepTimerPreset.endOfEpisode.label
        default:
            let total = Int(max(0, appModel.playback?.sleepTimerRemaining ?? 0))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let time = max(0, time)
        let hours = Int(time) / 3600
        let minutes = Int(time) % 3600 / 60
        let seconds = Int(time) % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}

/// Identifies the episode and its art candidates, even when two episodes share the same show cover.
struct NowPlayingBackdropRequest: Hashable {
    let episodeID: UUID
    let candidates: [URL]

    struct SampleKey: Hashable {
        let request: NowPlayingBackdropRequest
        let image: ObjectIdentifier?
    }

    func sampleKey(for image: UIImage?) -> SampleKey {
        SampleKey(request: self, image: image.map(ObjectIdentifier.init))
    }

    @MainActor
    func publishAfter<Value>(
        expect image: UIImage?,
        current: @MainActor () -> (NowPlayingBackdropRequest, UIImage?)?,
        operation: @MainActor () async -> Value,
        publish: @MainActor (Value) -> Void
    ) async {
        let value = await operation()
        guard !Task.isCancelled, let (request, liveImage) = current(),
              request == self, liveImage === image else { return }
        publish(value)
    }
}

/// A native slider with explicit completion for release inside/outside the track and cancellation.
/// Keeps finger preview out of the playback model, but never leaves the preview active after the
/// UIKit tracking sequence finishes. VoiceOver's adjustable actions retain Jimmy's skip intervals.
private struct PlaybackSeekSlider: UIViewRepresentable {
    let position: TimeInterval
    let duration: TimeInterval
    let spokenValue: String
    let onPreview: (TimeInterval) -> Void
    let onCommit: (TimeInterval) -> Void
    let onCancel: () -> Void
    let onIncrement: () -> Void
    let onDecrement: () -> Void

    func makeUIView(context: Context) -> Control {
        let slider = Control()
        slider.isContinuous = true
        slider.minimumTrackTintColor = .clear
        slider.maximumTrackTintColor = .clear
        let thumb = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 32)).image { _ in }
        slider.setThumbImage(thumb, for: .normal)
        slider.accessibilityLabel = "Playback position"
        slider.accessibilityIdentifier = "Playback position"
        slider.addTarget(slider, action: #selector(Control.touchUp), for: [.touchUpInside, .touchUpOutside])
        return slider
    }

    /// Fills the offered height rather than UISlider's intrinsic 31 pt, so the whole frame takes touches.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width,
               height: proposal.height ?? uiView.intrinsicContentSize.height)
    }

    func updateUIView(_ slider: Control, context: Context) {
        slider.maximumValue = Float(duration)
        if !slider.hasFingerPreview { slider.setValue(Float(position), animated: false) }
        slider.accessibilityValue = spokenValue
        slider.onPreview = onPreview
        slider.onCommit = onCommit
        slider.onCancel = onCancel
        slider.onIncrement = onIncrement
        slider.onDecrement = onDecrement
    }

    final class Control: UISlider {
        var onPreview: ((TimeInterval) -> Void)?
        var onCommit: ((TimeInterval) -> Void)?
        var onCancel: (() -> Void)?
        var onIncrement: (() -> Void)?
        var onDecrement: (() -> Void)?
        private(set) var hasFingerPreview = false
        // UIControl can end a tracking sequence with no UITouch. Preserve the last actual
        // touch coordinate, not the UISlider value which UIKit may update internally.
        private var lastFingerX: CGFloat?

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            _ = super.beginTracking(touch, with: event)
            hasFingerPreview = true
            updatePreview(at: touch.location(in: self).x)
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            _ = super.continueTracking(touch, with: event)
            updatePreview(at: touch.location(in: self).x)
            return true
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            // UIKit can deliver touch-up without matching endTracking, notably on a brief tap.
            finishTracking(at: touches.first?.location(in: self).x)
            super.touchesEnded(touches, with: event)
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            finishTracking(at: touch?.location(in: self).x)
            super.endTracking(touch, with: event)
        }

        @objc func touchUp() {
            // Some UIControl paths dispatch only the public terminal action.
            finishTracking(at: nil)
        }

        private func finishTracking(at x: CGFloat?) {
            // UIKit may deliver both responders and a control event for the same touch.
            guard hasFingerPreview else { return }
            let releaseX = x ?? lastFingerX
            hasFingerPreview = false
            lastFingerX = nil
            guard let releaseX else { onCancel?(); return }
            let target = position(for: releaseX)
            setValue(Float(target), animated: false)
            onCommit?(target)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            discardTracking()
            super.touchesCancelled(touches, with: event)
        }

        override func cancelTracking(with event: UIEvent?) {
            discardTracking()
            super.cancelTracking(with: event)
        }

        private func discardTracking() {
            guard hasFingerPreview else { return }
            hasFingerPreview = false
            lastFingerX = nil
            onCancel?()
        }

        private func updatePreview(at x: CGFloat) {
            lastFingerX = x
            let target = position(for: x)
            setValue(Float(target), animated: false)
            onPreview?(target)
        }

        private func position(for x: CGFloat) -> TimeInterval {
            let width = EpisodeRuler.travel(in: bounds.width)
            guard width > 0 else { return TimeInterval(value) }
            let distance = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - x : x - bounds.minX
            let fraction = min(1, max(0, (distance - EpisodeRuler.inset) / width))
            return TimeInterval(minimumValue) + TimeInterval(fraction) * TimeInterval(maximumValue - minimumValue)
        }

        override func accessibilityIncrement() { onIncrement?() }
        override func accessibilityDecrement() { onDecrement?() }
    }
}

/// Artwork corners at 0.18 of the side, continuous.
private extension ArtworkContrast {
    /// Above this luminance a dark-appearance backdrop is dimmed, so white text and glyphs read at 10:1 on it.
    static let darkBackdropLuminance = 0.05

    /// This color scaled toward black, keeping its hue, until its luminance is at most `darkBackdropLuminance`.
    var subdued: ArtworkContrast {
        guard luminance > Self.darkBackdropLuminance else { return self }
        func scaled(_ factor: Double) -> ArtworkContrast {
            ArtworkContrast(red: red * factor, green: green * factor, blue: blue * factor)
        }
        // Luminance only falls as the factor does, so halving the interval converges on the brightest match.
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if scaled(mid).luminance > Self.darkBackdropLuminance { high = mid } else { low = mid }
        }
        return scaled(low)
    }
}

struct BounceButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.76 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .spring(duration: configuration.isPressed ? 0.12 : 0.32,
                                                     bounce: configuration.isPressed ? 0 : 0.22),
                       value: configuration.isPressed)
    }
}

struct RoutePickerViewRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.label
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

#Preview {
    ExpandedNowPlayingView()
}

private struct EpisodeRuler: View {
    static let inset: CGFloat = 2

    static func travel(in width: CGFloat) -> CGFloat {
        max(0, width - 2 * inset)
    }

    let position: TimeInterval
    let duration: TimeInterval
    let starts: [TimeInterval]
    let dragging: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Canvas { context, size in
            let width = Self.travel(in: size.width)
            let count = max(1, Int(width / 5))
            func coordinate(_ time: TimeInterval) -> CGFloat {
                Self.inset + width * min(1, max(0, time / max(duration, 1)))
            }
            let head = coordinate(position)
            func tick(_ x: CGFloat, _ height: CGFloat, _ thickness: CGFloat, _ opacity: Double) {
                let rect = CGRect(x: x - thickness / 2, y: (size.height - height) / 2,
                                  width: thickness, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: thickness / 2),
                             with: .color(.primary.opacity(opacity)))
            }
            for index in 0...count {
                let x = Self.inset + width * CGFloat(index) / CGFloat(count)
                guard abs(x - head) > 4 else { continue }
                tick(x, index.isMultiple(of: 5) ? 16 : 9, 2, x < head ? 0.9 : 0.3)
            }
            for start in starts where start > 0 && start < duration {
                tick(coordinate(start), 24, 2, 0.85)
            }
            tick(head, 32, 4, 1)
        }
        .flipsForRightToLeftLayoutDirection(true)
        .scaleEffect(x: 1, y: dragging ? 1.3 : 1)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: dragging)
    }
}
