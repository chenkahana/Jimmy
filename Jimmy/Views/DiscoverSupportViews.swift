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
    @ScaledMetric(relativeTo: .body) private var scaledDiameter: CGFloat = 36

    var body: some View {
        Button {
            if !isSubscribed && !isProcessing { onSubscribe() }
        } label: {
            Group {
                if isProcessing {
                    ProgressView()
                } else {
                    Image(systemName: isSubscribed ? "checkmark" : "plus")
                        .font(.jimmy(.body, weight: .semibold))
                }
            }
            .foregroundStyle(isSubscribed ? Color.accentColor : .primary)
            .frame(width: min(scaledDiameter, 56), height: min(scaledDiameter, 56))
            .background(JimmyDesign.Palette.fieldFill, in: Circle())
            .hitTarget()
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
                            .font(.jimmy(.title3))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .frame(minWidth: 28, alignment: .leading)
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
                            .font(.jimmy(.body, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text(subtitle)
                            .font(.jimmy(.footnote))
                            .foregroundStyle(JimmyDesign.Palette.mutedText)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    .multilineTextAlignment(.leading)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                .frame(maxWidth: .infinity, minHeight: JimmyDesign.minHit, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(index.map { String(localized: "Number \($0): \(result.title), \(subtitle)") }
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
        DiscoverShowRow(index: nil, result: result, subtitle: QueueTimeFormat.line([result.author, DiscoverTopic.title(result.genre)]),
                        isSubscribed: isSubscribed, isProcessing: isProcessing,
                        onOpen: onOpen, onSubscribe: onSubscribe)
    }
}

/// The private preview plays independently of the Store. No Queue or Follow action is offered.
struct PrivateHPRPreviewCard: View {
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
                .font(.jimmy(.title2, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Hosted by \(episode.host)")
                .foregroundStyle(.secondary)
            Link(episode.show, destination: PrivateHPRPreview.publisherURL)
                .font(.jimmy(.footnote))
            Link("Episode source", destination: episode.sourceURL)
                .font(.jimmy(.footnote))
            Link(episode.licenseTitle, destination: episode.licenseURL)
                .font(.jimmy(.footnote))
            reason
                .font(.jimmy(.footnote))
                .foregroundStyle(.secondary)
            Button(action: onPlay) {
                if isLoading {
                    ProgressView("Verifying publisher audio…")
                } else {
                    Label("Play", systemImage: "play.fill")
                }
            }
            .buttonStyle(.glassProminent)
            .jimmyProminentTint()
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
