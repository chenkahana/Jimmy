//
//  ExpandedNowPlayingView.swift
//  Jimmy
//
//  The full-screen player: artwork on a flat backdrop sampled from it, the scrubber, transport in one glass
//  capsule, and speed, sleep and chapters in one bottom panel.
//

import SwiftUI
import AVKit
import JimmyKit

struct ExpandedNowPlayingView: View {
    @StateObject private var viewModel = CurrentPlayViewModel.shared
    @ObservedObject private var settings = SettingsViewModel.shared
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .title) private var skipGlyph: CGFloat = 28
    @ScaledMetric(relativeTo: .title) private var playGlyph: CGFloat = 30

    /// The artwork's color when it is legible; `nil` falls back to the system background.
    @State private var backdrop: ArtworkContrast?
    @State private var panel: Panel?
    /// Whether the episode has chapters; the Chapters button only shows when it does.
    @State private var hasChapters = false
    /// The scrubber's position while it is being dragged.
    @State private var scrubPosition: TimeInterval?
    @State private var scrubsEnded = 0
    /// Counts skips, so each one bounces its glyph and ticks once.
    @State private var skipsBack = 0
    @State private var skipsForward = 0
    private let onClose: (() -> Void)?

    private enum Panel { case speed, sleep, chapters }
    private static let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private static let speedRange: ClosedRange<Double> = 0.5...3.0

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            (backdrop?.color ?? Color(.systemBackground)).ignoresSafeArea()

            if let episode = viewModel.currentPlayingEpisode {
                playerLayout(for: episode)
                    .accessibilityHidden(panel != nil)
                    .task(id: artworkURL(for: episode)) {
                        guard let url = artworkURL(for: episode),
                              let color = await ArtworkColorExtractor.dominantColor(of: url) else {
                            backdrop = nil
                            return
                        }
                        backdrop = ArtworkContrast(color.resolve(in: EnvironmentValues())).usable
                    }
                    .task(id: episode.id) {
                        hasChapters = !(await appModel.chapters(for: episode.id)).isEmpty
                    }
            } else {
                ContentUnavailableView {
                    Label("Nothing Is Playing", systemImage: "play.circle")
                } description: {
                    Text("Episodes you play appear here.")
                } actions: {
                    Button("Close", action: closePlayer)
                        .buttonStyle(.borderedProminent)
                }
            }

            if let panel {
                BottomPanel(tint: backdrop, maxHeight: 0.6, onDismiss: { show(nil) }, content: {
                    panelContent(panel)
                })
                .zIndex(1)
            }
        }
        .environment(\.colorScheme, backdrop?.colorScheme ?? colorScheme)
    }

    // MARK: - Player

    @ViewBuilder
    private func playerLayout(for episode: Episode) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                player(for: episode, includesTopBar: false)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                topBar(for: episode)
                    .padding(.horizontal, JimmyDesign.Spacing.xl)
                    .padding(.vertical, JimmyDesign.Spacing.xs)
                    .background(backdrop?.color ?? Color(.systemBackground))
            }
        } else {
            player(for: episode)
        }
    }

    private func player(for episode: Episode, includesTopBar: Bool = true) -> some View {
        VStack(spacing: JimmyDesign.Spacing.lg) {
            if includesTopBar { topBar(for: episode) }
            artwork(for: episode)

            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                Text(episode.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                if let show = viewModel.getPodcast(for: episode)?.title {
                    Text(show)
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            scrubber
            transport
            secondaryControls
            Spacer(minLength: 0)
        }
        .padding(.horizontal, JimmyDesign.Spacing.xl)
        .padding(.bottom, JimmyDesign.Spacing.sm)
        .foregroundStyle(.primary)
    }

    private func topBar(for episode: Episode) -> some View {
        HStack {
            Button(action: closePlayer) {
                Image(systemName: "chevron.down")
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 22, weight: .semibold) : .title3.weight(.semibold))
                    .hitTarget()
            }
            .accessibilityLabel("Close Now Playing")

            Spacer()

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

    private func artwork(for episode: Episode) -> some View {
        let podcastName = viewModel.getPodcast(for: episode)?.title ?? ""
        let url = artworkURL(for: episode)
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                BulletproofAsyncImage(url: url) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    Color(.systemGray5)
                }
            }
            .clipShape(ArtworkShape())
            .background { artworkGlow(url: url) }
            .frame(maxWidth: 400)
            .layoutPriority(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(podcastName.isEmpty
                ? "Artwork for \(episode.title)"
                : "Artwork for \(episode.title) from \(podcastName)")
            .accessibilityAddTraits(.isImage)
    }

    /// The glow is the cover itself, blurred, pushed in saturation and scaled a little past the edges, behind
    /// the cover. It follows any artwork with no color extraction (craft rule 23). It is one static image, so
    /// it costs one blur when the artwork changes and nothing per frame. With Reduce Transparency it is the
    /// plain shadow instead.
    @ViewBuilder
    private func artworkGlow(url: URL?) -> some View {
        if reduceTransparency {
            ArtworkShape()
                .fill(Color.black)
                .shadow(color: JimmyDesign.Shadow.artworkColor, radius: JimmyDesign.Shadow.artworkRadius,
                        x: 0, y: JimmyDesign.Shadow.artworkY)
        } else {
            BulletproofAsyncImage(url: url) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                Color.clear
            }
            .clipShape(ArtworkShape())
            .saturation(JimmyDesign.ArtworkGlow.saturation)
            .blur(radius: JimmyDesign.ArtworkGlow.blur)
            .scaleEffect(JimmyDesign.ArtworkGlow.scale)
            .opacity(JimmyDesign.ArtworkGlow.opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // A paused SwiftUI Slider can emit value changes without forwarding the matching
    // editing-end callback. A simultaneous release commits the last reported native value.
    private func commitScrub() {
        guard let target = scrubPosition else { return }
        scrubPosition = nil
        viewModel.seek(to: target)
        scrubsEnded += 1
    }

    private var scrubber: some View {
        let duration = appModel.playback?.duration ?? 0
        let position = scrubPosition ?? appModel.playback?.position ?? 0
        return VStack(spacing: JimmyDesign.Spacing.xs) {
            Slider(
                value: Binding(
                    get: { position },
                    set: { newValue in
                        if scrubPosition != nil {
                            scrubPosition = newValue
                        } else {
                            viewModel.seek(to: newValue)
                        }
                    }
                ),
                in: 0...max(duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrubPosition = position
                    } else {
                        commitScrub()
                    }
                }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 0).onEnded { _ in
                    // Allow the native Slider to deliver its final binding update first.
                    Task { @MainActor in
                        guard appModel.playback?.isPlaying == false else { return }
                        commitScrub()
                    }
                },
                including: appModel.playback?.isPlaying == false ? .all : .none
            )
            .tint(.accentColor)
            .sensoryFeedback(.selection, trigger: scrubsEnded)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatTime(position)) of \(formatTime(duration))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: viewModel.skipForward()
                case .decrement: viewModel.skipBackward()
                @unknown default: break
                }
            }

            // While scrubbing, the times grow and go full strength so the target reads under the finger.
            HStack {
                Text(formatTime(position))
                Spacer()
                Text("\u{2212}\(formatTime(duration - position))")
            }
            .font(scrubPosition == nil ? .caption : .subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(scrubPosition == nil ? AnyShapeStyle(secondaryText) : AnyShapeStyle(.primary))
            .accessibilityHidden(true)
        }
    }

    private var transport: some View {
        let back = Int(settings.skipBackwardDuration)
        let forward = Int(settings.skipForwardDuration)
        let isPlaying = appModel.playback?.isPlaying ?? false
        return HStack(spacing: JimmyDesign.Spacing.xl) {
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
                    .font(.system(size: min(playGlyph, 44), weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 72, height: 72)
                    .background(Color.accentColor, in: .circle)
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
        .padding(JimmyDesign.Spacing.sm)
        .glassEffect(.regular.interactive(), in: .capsule)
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
            if hasChapters {
                Button { show(.chapters) } label: {
                    Text("Chapters").hitTarget()
                }
                Spacer()
            }
            RoutePickerViewRepresentable()
                .frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")
        }
        .font(.subheadline.weight(.medium))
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
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(speedText(settings.playbackSpeed))
                        .font(.title2.weight(.semibold))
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
                .font(.footnote)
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

    /// Secondary text stays full strength on artwork color, where a translucent label could miss 4.5:1.
    private var secondaryText: HierarchicalShapeStyle {
        backdrop == nil ? .secondary : .primary
    }

    private func artworkURL(for episode: Episode) -> URL? {
        episode.artworkURL ?? viewModel.getPodcast(for: episode)?.artworkURL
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

/// Artwork corners at 0.18 of the side, continuous.
private nonisolated struct ArtworkShape: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.18, style: .continuous).path(in: rect)
    }
}

struct BounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.motion, value: configuration.isPressed)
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
