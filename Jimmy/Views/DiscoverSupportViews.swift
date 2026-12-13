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
                        .font(.jimmy(.body).weight(.semibold))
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
                            .font(.jimmy(.body).weight(.semibold))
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
