import SwiftUI

private enum DiscoverRowMetrics {
    static let artworkSize: CGFloat = 56
    /// Artwork corners are 0.18 of the side (docs/design.md).
    static let artworkRadius: CGFloat = artworkSize * 0.18
}

/// Follow is a separate, explicit action; opening a show never subscribes or queues it.
private struct DiscoverSubscribeButton: View {
    let title: String
    let isSubscribed: Bool
    var isProcessing: Bool = false
    let onSubscribe: () -> Void

    var body: some View {
        Button {
            if !isSubscribed && !isProcessing { onSubscribe() }
        } label: {
            DiscoverActionCapsule(
                isProcessing ? "Following…" : (isSubscribed ? "Following" : "Follow"),
                symbol: isSubscribed ? "checkmark" : "plus",
                foreground: isSubscribed || isProcessing ? .secondary : .primary,
                fill: JimmyDesign.Palette.fieldFill
            )
        }
        .buttonStyle(.plain)
        .disabled(isSubscribed || isProcessing)
        .accessibilityLabel(isProcessing ? "Following \(title)…" : (isSubscribed ? "Following \(title)" : "Follow \(title)"))
    }
}

/// The chart/search cell keeps its open-show and Follow buttons as siblings.
private struct DiscoverShowRow: View {
    let index: Int?
    let result: PodcastSearchResult
    let subtitle: String
    let isSubscribed: Bool
    let isProcessing: Bool
    let onOpen: () -> Void
    let onSubscribe: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: JimmyDesign.Spacing.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: JimmyDesign.Spacing.sm))
        layout {
            Button(action: onOpen) {
                HStack(spacing: JimmyDesign.Spacing.sm) {
                    if let index {
                        Text("\(index)")
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    PodcastArtworkView(
                        artworkURL: result.artworkURL,
                        size: DiscoverRowMetrics.artworkSize,
                        cornerRadius: DiscoverRowMetrics.artworkRadius
                    )
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, minHeight: JimmyDesign.minHit, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(index.map { "Number \($0): \(result.title), \(subtitle)" }
                                ?? "\(result.title), \(subtitle)")

            DiscoverSubscribeButton(
                title: result.title,
                isSubscribed: isSubscribed,
                isProcessing: isProcessing,
                onSubscribe: onSubscribe
            )
        }
        .padding(.vertical, JimmyDesign.Spacing.xs)
    }
}

struct DiscoverTopShowRow: View {
    let index: Int?
    let result: PodcastSearchResult
    let isSubscribed: Bool
    let isProcessing: Bool
    let onOpen: () -> Void
    let onSubscribe: () -> Void

    var body: some View {
        DiscoverShowRow(index: index, result: result, subtitle: result.author,
                        isSubscribed: isSubscribed, isProcessing: isProcessing,
                        onOpen: onOpen, onSubscribe: onSubscribe)
    }
}

struct DiscoverSearchResultRow: View {
    let result: PodcastSearchResult
    let isSubscribed: Bool
    let isProcessing: Bool
    let onOpen: () -> Void
    let onSubscribe: () -> Void

    var body: some View {
        DiscoverShowRow(index: nil, result: result, subtitle: "\(result.author) · \(result.genre)",
                        isSubscribed: isSubscribed, isProcessing: isProcessing,
                        onOpen: onOpen, onSubscribe: onSubscribe)
    }
}

struct DiscoverTopicGrid: View {
    let topics: [String]
    let onOpen: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: JimmyDesign.Spacing.sm), count: count),
                  alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
            ForEach(topics, id: \.self) { topic in
                Button { onOpen(topic) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(topic)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: JimmyDesign.Spacing.xs)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, JimmyDesign.Spacing.md)
                    .padding(.vertical, JimmyDesign.Spacing.xs)
                    .frame(minHeight: JimmyDesign.minHit)
                    .background(JimmyDesign.Palette.fieldFill, in: .rect(cornerRadius: JimmyDesign.Radius.md))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, JimmyDesign.Spacing.sm)
    }
}

/// Presentation only. A future catalog adapter must supply verified content and real actions.
/// This type deliberately knows neither catalog GUIDs nor Store Queue IDs.
struct DiscoverEpisodeFeature {
    let title: String
    let show: String
    let reason: String?
    let artworkURL: URL?
    let isQueued: Bool
    let onPlay: () -> Void
    let onAddToQueue: () -> Void
}

struct DiscoverEpisodeFeatureCard: View {
    let episode: DiscoverEpisodeFeature
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: JimmyDesign.Spacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: JimmyDesign.Spacing.sm))
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.md) {
            PodcastArtworkView(artworkURL: episode.artworkURL, size: 76, cornerRadius: 13.68)
                .accessibilityHidden(true)
            Text(episode.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(episode.show)
                .foregroundStyle(.secondary)
            if let reason = episode.reason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
            layout {
                Button(action: episode.onPlay) {
                    DiscoverActionCapsule("Play", symbol: "play.fill", foreground: .white,
                                          fill: .accentColor, expands: true)
                }
                .buttonStyle(.plain)
                Button(action: episode.onAddToQueue) {
                    DiscoverActionCapsule(episode.isQueued ? "In Queue" : "Add to Queue",
                                          symbol: episode.isQueued ? "checkmark" : "text.badge.plus",
                                          foreground: .primary, fill: JimmyDesign.Palette.fieldFill, expands: true)
                }
                .buttonStyle(.plain)
                .disabled(episode.isQueued)
            }
        }
        .padding(JimmyDesign.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JimmyDesign.Palette.fieldFill.opacity(0.55), in: .rect(cornerRadius: JimmyDesign.Radius.md))
    }
}

private struct DiscoverActionCapsule: View {
    let title: LocalizedStringKey
    let symbol: String
    let foreground: Color
    let fill: Color
    var expands: Bool

    init(_ title: LocalizedStringKey, symbol: String, foreground: Color, fill: Color, expands: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.foreground = foreground
        self.fill = fill
        self.expands = expands
    }

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, JimmyDesign.Spacing.sm)
            .padding(.vertical, JimmyDesign.Spacing.xs)
            .frame(minWidth: JimmyDesign.minHit, maxWidth: expands ? .infinity : nil, minHeight: JimmyDesign.minHit)
            .foregroundStyle(foreground)
            .background(fill, in: Capsule())
            .contentShape(Rectangle())
    }
}
