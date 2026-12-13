import JimmyKit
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

/// The private preview plays independently of the Store. No Queue or Follow action is offered.
struct DiscoverEpisodeFeatureCard: View {
    let episode: DiscoverRecommendationAdapter.Card
    let isLoading: Bool
    let onPlay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
            Image(systemName: "waveform")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(episode.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Hosted by \(episode.host)")
                .foregroundStyle(.secondary)
            Link(episode.show, destination: PrivateHPRPreview.publisherURL)
                .font(.footnote)
            Link("Episode source", destination: episode.sourceURL)
                .font(.footnote)
            Link(episode.licenseTitle, destination: episode.licenseURL)
                .font(.footnote)
            reason
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(action: onPlay) {
                if isLoading {
                    ProgressView("Verifying publisher audio…")
                } else {
                    Label("Play", systemImage: "play.fill")
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(isLoading)
            .accessibilityLabel(isLoading ? "Verifying publisher audio" : "Play \(episode.title)")
        }
        .padding(JimmyDesign.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JimmyDesign.Palette.fieldFill.opacity(0.55), in: .rect(cornerRadius: JimmyDesign.Radius.md))
    }

    private var reason: Text {
        switch episode.reason {
        case .selectedTopic(let id):
            if id == DiscoverRecommendationAdapter.pilotTopic {
                Text("Matches your selected TTS and open-source licensing topic")
            } else {
                Text("Matches a topic you selected")
            }
        case .observedListeningTopic: Text("Matches a topic you listened to")
        case .editorial: Text("Editor’s pick")
        case .popular: Text("From the episode charts")
        }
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
