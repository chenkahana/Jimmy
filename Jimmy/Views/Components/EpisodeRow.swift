import SwiftUI
import JimmyKit

/// The list an episode row sits in. The Queue is the starting point; a show page adds a short
/// description and room for a longer title; Library keeps the show name like the Queue.
enum EpisodeRowStyle {
    case show, queue, library

    /// Artwork side at the default text size, before Dynamic Type scaling.
    var artworkSide: CGFloat { self == .queue ? 60 : 56 }
    var titleLineLimit: Int { self == .show ? 3 : 2 }
    var showsSnippet: Bool { self == .show }
    /// A show page is one show, so its rows don't repeat the show's name.
    var showsShowTitle: Bool { self != .show }
    /// The accent dot for unplayed episodes, where a list mixes played and unplayed ones.
    var marksUnplayed: Bool { self != .queue }
}

/// What one episode row shows, independent of the list's data model.
struct EpisodeRowModel: Equatable {
    var id: UUID
    var title: String
    var showTitle: String?
    var description: String?
    var episodeArtworkURL: URL?
    var showArtworkURL: URL?
    var publishedDate: Date?
    var duration: TimeInterval?
    var position: TimeInterval = 0
    var isPlayed = false
    var isNew = false
    var podcastID: UUID?
    /// The episode loaded in the player, playing or paused.
    var isCurrent = false
    var isPlaying = false
    /// Why the episode is suggested, shown under the metadata line (Suggestions only).
    var reason: String?

    /// The listened fraction, only for a started, unfinished episode of known, finite length.
    var progress: Double? {
        guard !isPlayed, let duration, duration.isFinite, duration > 0,
              position.isFinite, position > 0 else { return nil }
        return min(max(position / duration, 0), 1)
    }

    /// "Played", "38 min left" or "58 min"; nil when the length is unknown.
    var timeLabel: String? {
        if isPlayed { return String(localized: "Played") }
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        if progress != nil {
            return QueueTimeFormat.timeLeft(duration - position)
        }
        return QueueTimeFormat.duration(duration)
    }

    /// The pieces after the show name: time, then date on mixed lists; date, then time on a show page.
    /// `omitsPlayed` drops "Played" where a separate Played control already says it.
    func detailParts(for style: EpisodeRowStyle, omitsPlayed: Bool = false) -> [String] {
        let time = (omitsPlayed && isPlayed) ? nil : timeLabel
        let age = publishedDate.map { QueueTimeFormat.age(of: $0) }
        let parts = style == .show ? [age, time] : [time, age]
        return parts.compactMap { $0 }
    }

    /// The show name, where the list mixes shows and the name is known.
    func visibleShowTitle(for style: EpisodeRowStyle) -> String? {
        guard style.showsShowTitle, let showTitle, !showTitle.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        return showTitle
    }

    /// The plain-text description line on a show page, or nil when there is nothing to show.
    @MainActor
    func snippet(for style: EpisodeRowStyle) -> String? {
        guard style.showsSnippet else { return nil }
        return EpisodeSnippets.snippet(for: id, description: description)
    }

    /// One VoiceOver label: title, show, time and date, then state. The description is left out to
    /// keep the row short; it is offered as custom content and in full on the episode page.
    /// `omitsPlayed` where a separate Played control follows and says it.
    func accessibilityLabel(for style: EpisodeRowStyle, omitsPlayed: Bool = false) -> String {
        var parts = [title]
        if let show = visibleShowTitle(for: style) { parts.append(show) }
        parts += detailParts(for: style, omitsPlayed: omitsPlayed)
        if isCurrent {
            parts.append(isPlaying ? String(localized: "Playing") : String(localized: "Paused"))
        } else if style.marksUnplayed, !isPlayed, progress == nil {
            parts.append(String(localized: "Unplayed"))
        }
        if let reason { parts.append(reason) }
        return parts.joined(separator: ", ")
    }
}

extension EpisodeRowModel {
    /// A stored episode with its progress, as `AppModel`'s `Store` publishes it.
    init(item: EpisodeListItem, showTitle: String?, showArtworkURL: URL?, playback: Playback?) {
        let isCurrent = playback?.currentEpisode?.id == item.episode.id
        self.init(
            id: item.episode.id,
            title: item.episode.title,
            showTitle: showTitle,
            description: item.episode.description,
            episodeArtworkURL: item.episode.artworkURL,
            showArtworkURL: showArtworkURL,
            publishedDate: item.episode.publishedDate,
            duration: item.progress?.duration ?? item.episode.duration,
            position: item.progress?.position ?? 0,
            isPlayed: item.progress?.isFinished ?? false,
            isNew: item.episode.isNew,
            podcastID: item.episode.podcastID,
            isCurrent: isCurrent,
            isPlaying: isCurrent && (playback?.isPlaying ?? false)
        )
    }

    /// An episode in the app's older model, as the Queue and a show preview hold them.
    init(episode: Jimmy.Episode, showTitle: String?, showArtworkURL: URL?, playback: Playback?) {
        let isCurrent = playback?.currentEpisode?.id == episode.id
        self.init(
            id: episode.id,
            title: episode.title,
            showTitle: showTitle,
            description: episode.description,
            episodeArtworkURL: episode.artworkURL,
            showArtworkURL: showArtworkURL,
            publishedDate: episode.publishedDate,
            duration: episode.duration,
            position: episode.playbackPosition,
            isPlayed: episode.played || episode.status.contains(.played),
            isNew: episode.isNew,
            podcastID: episode.podcastID,
            isCurrent: isCurrent,
            isPlaying: isCurrent && (playback?.isPlaying ?? false)
        )
    }
}

/// Plain-text description lines, cleaned once per episode and description rather than on every
/// redraw (a playing episode redraws its list on each progress tick).
@MainActor
enum EpisodeSnippets {
    private static var cache: [UUID: (sourceHash: Int, snippet: String?)] = [:]

    static func snippet(for id: UUID, description: String?) -> String? {
        guard let description, !description.isEmpty else { return nil }
        let sourceHash = description.hashValue
        if let hit = cache[id], hit.sourceHash == sourceHash { return hit.snippet }
        let snippet = description.plainTextSnippet
        if cache.count >= 2_000 { cache.removeAll(keepingCapacity: true) }
        cache[id] = (sourceHash, snippet)
        return snippet
    }
}

/// One episode row: artwork and text open the episode; `trailing` (Play/Pause or More) is a
/// sibling control, never nested inside the open button. At accessibility text sizes the row
/// stacks: artwork and the control on top, the text across the full width below.
struct EpisodeRow<Trailing: View>: View {
    let style: EpisodeRowStyle
    let model: EpisodeRowModel
    /// A tappable "Played" under the text that marks the episode unplayed (followed shows).
    var onPlayedTap: (() -> Void)?
    /// A hairline under the row, for stacks that aren't a `List` (Library). Lists draw their own.
    var showsBottomDivider = false
    var marksSeenWhenVisible = false
    let onOpen: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.jimmyTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var artworkScale: CGFloat = 1
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .footnote) private var dotSide: CGFloat = 7

    private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }
    private var artworkSide: CGFloat { min(style.artworkSide * artworkScale, 88) }
    /// Keep the cover and controls centered against the entire Queue card, including progress.
    private var rowAlignment: VerticalAlignment { style == .queue ? .center : .top }
    private var queuePalette: JimmyDesign.QueuePalette {
        .init(scheme: scheme, theme: theme.palette, increased: contrast == .increased)
    }
    var body: some View {
        let snippet = model.snippet(for: style)
        Group {
            if isStacked { stacked(snippet) } else { horizontal(snippet) }
        }
        .padding(.vertical, JimmyDesign.Spacing.sm)
        .overlay(alignment: .bottom) {
            if showsBottomDivider {
                Rectangle()
                    .fill(JimmyDesign.Palette.divider)
                    .frame(height: 1 / displayScale)
                    .padding(.leading, isStacked ? 0 : artworkSide + JimmyDesign.Spacing.md)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Layouts

    private func horizontal(_ snippet: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The complete text block, including progress, shares one center line with the
            // artwork and the Play/More stack; title animation never changes the proposed height.
            HStack(alignment: rowAlignment, spacing: JimmyDesign.Spacing.md) {
                openButton(snippet) {
                    HStack(alignment: rowAlignment, spacing: JimmyDesign.Spacing.md) {
                        artwork
                        textColumn(snippet)
                    }
                }
                trailing()
                    .frame(minHeight: artworkSide)
            }
            playedControl
                .padding(.leading, artworkSide + JimmyDesign.Spacing.md)
        }
        // The divider starts where the text does.
        .alignmentGuide(.listRowSeparatorLeading) { _ in artworkSide + JimmyDesign.Spacing.md }
    }

    private func stacked(_ snippet: String?) -> some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
            HStack(alignment: rowAlignment) {
                Button(action: onOpen) { artwork }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                Spacer(minLength: JimmyDesign.Spacing.md)
                trailing()
            }
            openButton(snippet) { textColumn(snippet) }
                .accessibilitySortPriority(1)
            playedControl
        }
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in dimensions[.leading] }
    }

    // MARK: - Pieces

    private func openButton<Label: View>(_ snippet: String?, @ViewBuilder _ label: () -> Label) -> some View {
        Button(action: onOpen) {
            label().contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.accessibilityLabel(for: style, omitsPlayed: onPlayedTap != nil))
        .accessibilityHint("Opens the episode")
        .accessibilityCustomContent(AccessibilityCustomContentKey("Description"), snippet.map { Text($0) })
        .accessibilityIdentifier("episode.row.\(model.id)")
    }

    private var artwork: some View {
        EpisodeArtwork(
            episodeArtworkURL: model.episodeArtworkURL,
            podcastArtworkURL: model.showArtworkURL,
            size: artworkSide,
            queueEpisodeID: style == .queue ? model.id : nil
        )
    }

    private func textColumn(_ snippet: String?) -> some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
            Group {
                if style == .queue {
                    QueueSlidingTitle(title: model.title)
                        .foregroundStyle(model.isPlayed ? queuePalette.muted : queuePalette.text)
                } else {
                    Text(model.title)
                        .foregroundStyle(model.isPlayed ? .secondary : .primary)
                        .lineLimit(isStacked ? nil : style.titleLineLimit)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.jimmy(.headline))
            .layoutPriority(1)
            .modifier(EpisodeSeenVisibility(
                episodeID: model.id, podcastID: model.podcastID, enabled: marksSeenWhenVisible && model.isNew
            ))

            if let snippet {
                Text(snippet)
                    .font(.jimmy(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(isStacked ? 3 : 2)
                    .multilineTextAlignment(.leading)
            }

            metadataLine

            if let reason = model.reason {
                HStack(alignment: .firstTextBaseline, spacing: JimmyDesign.Spacing.xs) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(reason)
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                        .lineLimit(isStacked ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
                .font(.jimmy(.footnote))
            }

            if let progress = model.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(style == .queue ? queuePalette.signal : .accentColor)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Show · 42 min left · 3d". The show name gives way before the time and date do.
    private var metadataLine: some View {
        let show = model.visibleShowTitle(for: style)
        let details = QueueTimeFormat.line(model.detailParts(for: style, omitsPlayed: onPlayedTap != nil))
        return HStack(alignment: .firstTextBaseline, spacing: JimmyDesign.Spacing.xs) {
            marker
            if isStacked {
                Text(QueueTimeFormat.line([show, details.isEmpty ? nil : details].compactMap { $0 }))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let show {
                        Text(QueueTimeFormat.line([show]))
                            .lineLimit(1)
                        if !details.isEmpty {
                            // Padding, not spaces: a right-to-left text loses the one at its edge.
                            Text(verbatim: "·").padding(.horizontal, 3)
                        }
                    }
                    Text(details)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
        .font(.jimmy(.footnote))
        .foregroundStyle(style == .queue ? queuePalette.muted : JimmyDesign.Palette.mutedText)
        .monospacedDigit()
    }

    @ViewBuilder
    private var marker: some View {
        if model.isCurrent {
            Image(systemName: "waveform")
                .foregroundStyle(style == .queue ? queuePalette.signal : .accentColor)
        } else if style.marksUnplayed, !model.isPlayed, model.progress == nil {
            Circle()
                .fill(Color.accentColor)
                .frame(width: dotSide, height: dotSide)
        }
    }

    @ViewBuilder
    private var playedControl: some View {
        if model.isPlayed, let onPlayedTap {
            Button(action: onPlayedTap) {
                Label("Played", systemImage: "checkmark")
                    .font(.jimmy(.footnote, weight: .medium))
                    .foregroundStyle(.secondary)
                    .hitTarget(alignment: .leading)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Played")
            .accessibilityHint("Marks the episode unplayed")
            .accessibilityIdentifier("episode.played.\(model.id)")
        }
    }
}

/// The More menu at the end of a show-page row: the row's commands, reachable without a swipe.
struct EpisodeMoreMenu<Content: View>: View {
    var glyphTint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            Group {
                if let glyphTint {
                    Image(systemName: "ellipsis")
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(glyphTint)
                } else {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.jimmy(.body, weight: .semibold))
            .hitTarget()
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .accessibilityLabel("More")
    }
}

/// Rows shaped like a show page's episodes, redacted, while they load.
struct EpisodePlaceholderRows: View {
    var body: some View {
        ForEach(0..<5, id: \.self) { index in
            EpisodeRow(
                style: .show,
                model: EpisodeRowModel(
                    id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)") ?? UUID(),
                    title: "An episode title that runs across two lines",
                    description: "A short description of what the episode covers, two lines long.",
                    publishedDate: .now,
                    duration: 2700,
                    isPlayed: true
                ),
                onOpen: {},
                trailing: { Color.clear.frame(width: JimmyDesign.minHit, height: JimmyDesign.minHit) }
            )
            .redacted(reason: .placeholder)
            .disabled(true)
            .accessibilityHidden(true)
        }
    }
}


/// A fixed-height, noninteractive viewport. VoiceOver reads the full title from the row button;
/// no horizontal gesture competes with the Queue's long-press, reordering, or scrolling.
private struct QueueSlidingTitle: View {
    let title: String
    @Environment(\.layoutDirection) private var uiDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var textWidth: CGFloat = 0
    @State private var epoch = Date()

    private var label: Text { Text(verbatim: title.split(whereSeparator: \.isNewline).joined(separator: " ")) }

    private var isRightToLeft: Bool {
        for scalar in title.unicodeScalars where CharacterSet.letters.contains(scalar) {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x1E800...0x1EEFF: return true
            default: return false
            }
        }
        return uiDirection == .rightToLeft
    }

    var body: some View {
        // Use a constant one-line typographic box, regardless of the true title's script or length.
        Text(verbatim: "Ag").lineLimit(1).hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { viewport in
                    let width = viewport.size.width
                    let height = viewport.size.height
                    let excess = max(0, textWidth - width)
                    if excess > 1, !reduceMotion, scenePhase == .active {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                            let offset = travel(excess: excess, time: context.date.timeIntervalSince(epoch))
                            label.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .position(x: isRightToLeft ? width - textWidth / 2 + offset : textWidth / 2 - offset,
                                          y: height / 2)
                        }
                    } else {
                        label.lineLimit(1).truncationMode(.tail)
                            .frame(width: width, height: height, alignment: isRightToLeft != (uiDirection == .rightToLeft) ? .trailing : .leading)
                    }
                }
                .clipped()
            }
            .overlay {
                label.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { value in
                        textWidth = value
                        epoch = .now
                    }
            }
            .onChange(of: title) { epoch = .now }
            .onChange(of: scenePhase) { epoch = .now }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private func travel(excess: CGFloat, time: TimeInterval) -> CGFloat {
        let pause: TimeInterval = 1.25
        let duration = max(0.5, Double(excess) / 28)
        let phase = max(0, time).truncatingRemainder(dividingBy: 2 * (pause + duration))
        let fraction: Double
        switch phase {
        case ..<pause: fraction = 0
        case ..<(pause + duration): fraction = (phase - pause) / duration
        case ..<(2 * pause + duration): fraction = 1
        default: fraction = 1 - (phase - 2 * pause - duration) / duration
        }
        return excess * CGFloat(fraction)
    }
}
