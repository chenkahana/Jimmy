import JimmyKit
import SwiftUI

/// Discover's page margin, shared by the hero, the shelves and the chart rows.
enum DiscoverLayout {
    static let margin: CGFloat = JimmyDesign.Spacing.lg
    static let sectionGap: CGFloat = JimmyDesign.Spacing.xxl
}

/// A section title with an optional line under it saying where its shows come from.
struct DiscoverSectionTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.jimmy(.title2))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.jimmy(.footnote))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Shelves

/// A horizontal shelf of square covers with the show name and a quieter line under each. The next cover
/// peeks in from the edge so the shelf reads as scrollable.
struct DiscoverShelf: View {
    let title: String
    let subtitle: String?
    let shows: [DiscoverLanding.RankedShow]
    let detail: (DiscoverLanding.RankedShow) -> String
    let sourceID: (DiscoverLanding.RankedShow) -> String
    let namespace: Namespace.ID
    let onOpen: (DiscoverLanding.RankedShow) -> Void

    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 148
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var side: CGFloat { min(scaledSide, 240) }

    var body: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.md) {
            DiscoverSectionTitle(title: title, subtitle: subtitle)
                .padding(.horizontal, DiscoverLayout.margin)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: JimmyDesign.Spacing.md + 2) {
                    ForEach(shows) { entry in
                        cover(entry)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, DiscoverLayout.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }

    private func cover(_ entry: DiscoverLanding.RankedShow) -> some View {
        Button { onOpen(entry) } label: {
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                PodcastArtworkView(artworkURL: entry.show.artworkURL, size: side, cornerRadius: side * 0.18)
                    .matchedTransitionSource(id: sourceID(entry), in: namespace)
                    .padding(.bottom, JimmyDesign.Spacing.xs)
                Text(entry.show.title)
                    .font(.jimmy(.headline))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail(entry))
                    .font(.jimmy(.footnote))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .frame(width: side, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.show.title), \(detail(entry))")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Topics

/// Apple names its topics in English for the chart Jimmy shows.
enum DiscoverTopic {
    /// The topic in the app's language; one Jimmy doesn't know keeps Apple's name.
    static func title(_ name: String) -> String {
        Bundle.main.localizedString(forKey: name, value: name, table: "Topics")
    }
}

/// All plus every topic in the chart. The selected chip is filled, so the scope never depends on color alone.
struct DiscoverTopicChips: View {
    let topics: [String]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: JimmyDesign.Spacing.sm) {
                chip(String(localized: "All"), label: String(localized: "All Topics"), isSelected: selection == nil) { selection = nil }
                ForEach(topics, id: \.self) { topic in
                    chip(DiscoverTopic.title(topic), isSelected: selection == topic) { selection = topic }
                }
            }
        }
        .contentMargins(.horizontal, DiscoverLayout.margin, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    private func chip(
        _ title: String, label: String? = nil, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.jimmy(.subheadline))
                .padding(.horizontal, JimmyDesign.Spacing.lg)
                .frame(minHeight: JimmyDesign.minHit)
                .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : .primary)
                .background(isSelected ? Color.primary : JimmyDesign.Palette.fieldFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
