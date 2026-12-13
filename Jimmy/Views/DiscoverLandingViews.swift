import JimmyKit
import SwiftUI

/// Discover's page margin, shared by the hero, the shelves and the chart rows.
enum DiscoverLayout {
    static let margin: CGFloat = JimmyDesign.Spacing.lg
    static let heroRadius: CGFloat = JimmyDesign.Radius.xl
    static let heroPadding: CGFloat = 20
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

// MARK: - Hero

/// Up to three top shows, one page at a time. Swipe or use the page controls; nothing advances by itself.
struct DiscoverFeatureCarousel<Card: View>: View {
    let featured: [DiscoverLanding.RankedShow]
    /// Builds a page from its show and the height it must at least fill.
    @ViewBuilder let card: (DiscoverLanding.RankedShow, CGFloat) -> Card
    @State private var visibleID: Int?
    /// Each page's natural height; every page grows to the tallest so the controls below don't jump.
    @State private var heights: [Int: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                // Spacing equals the margin, so a neighbouring page never shows as a sliver at the edge.
                HStack(alignment: .top, spacing: DiscoverLayout.margin) {
                    ForEach(featured) { entry in
                        // At accessibility sizes a page is already several screens tall; padding it to the
                        // tallest would only add an empty gap.
                        card(entry, dynamicTypeSize.isAccessibilitySize ? 0 : heights.values.max() ?? 0)
                            .onPreferenceChange(DiscoverFeatureHeightKey.self) { heights[entry.id] = $0 }
                            .containerRelativeFrame(.horizontal)
                            .id(entry.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, DiscoverLayout.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $visibleID)

            if featured.count > 1 {
                pageControls
            }
        }
        .onChange(of: featured.map(\.id)) { _, ids in
            heights = heights.filter { ids.contains($0.key) }
        }
    }

    private var current: Int {
        featured.firstIndex { $0.id == visibleID } ?? 0
    }

    private var pageControls: some View {
        HStack(spacing: 0) {
            ForEach(Array(featured.enumerated()), id: \.element.id) { page, entry in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.82)) {
                        visibleID = entry.id
                    }
                } label: {
                    Capsule()
                        .fill(page == current ? Color.primary : JimmyDesign.Palette.mutedText)
                        .frame(width: page == current ? 22 : 7, height: 7)
                        .hitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(page + 1) of \(featured.count): \(entry.show.title)")
                .accessibilityAddTraits(page == current ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct DiscoverFeatureHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One top show: its cover intact on a backdrop sampled from it, the chart rank, title and Follow.
/// Text on the backdrop is black or white, whichever passes 4.5:1; without a usable sample (near-white or
/// near-black art) the card is the system's secondary background with label colors.
struct DiscoverFeatureCard: View {
    let entry: DiscoverLanding.RankedShow
    let isSubscribed: Bool
    let isProcessing: Bool
    let onOpen: () -> Void
    let onFollow: () -> Void
    /// The carousel's tallest page, so swiping between pages doesn't change the hero's height.
    var minHeight: CGFloat = 0
    /// The artwork's dominant color if it was sampled ahead of time, so the page opens on it.
    var artworkColor: Color?

    /// The artwork's dominant color as sampled here, before any legibility check.
    @State private var sample: ArtworkContrast?
    /// Space added between the cover and the text to reach `minHeight`, so the text sits at the bottom.
    @State private var extraSpace: CGFloat = 0
    @State private var naturalHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var scaledCover: CGFloat = 148

    private var show: PodcastSearchResult { entry.show }

    /// In dark appearance a usable sample is taken halfway to black, so the hero sits in the dark page instead
    /// of glowing on it; the deeper color still has to pass `usable` or the sample is kept.
    private var shownBackdrop: ArtworkContrast? {
        let prefetched = artworkColor.map { ArtworkContrast($0.resolve(in: EnvironmentValues())) }
        guard let usable = (sample ?? prefetched)?.usable else { return nil }
        guard colorScheme == .dark else { return usable }
        let deep = ArtworkContrast(red: usable.red * 0.5, green: usable.green * 0.5, blue: usable.blue * 0.5)
        return deep.usable ?? usable
    }
    private var coverSide: CGFloat { min(scaledCover, dynamicTypeSize.isAccessibilitySize ? 120 : 200) }
    private var textColor: Color { shownBackdrop?.text.color ?? .primary }
    private var meta: String { [show.author, show.genre].filter { !$0.isEmpty }.joined(separator: " · ") }

    var body: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
                    HStack(alignment: .top) {
                        PodcastArtworkView(artworkURL: show.artworkURL, size: coverSide, cornerRadius: coverSide * 0.18)
                            .shadow(color: JimmyDesign.Shadow.artworkColor, radius: JimmyDesign.Shadow.artworkRadius,
                                    y: JimmyDesign.Shadow.artworkY)
                        Spacer(minLength: JimmyDesign.Spacing.md)
                        // The chart rank, set large: the hero is a ranking, so its number is the headline.
                        Text("\(entry.rank)")
                            .font(.custom(JimmyDesign.Typography.family, size: 96, relativeTo: .largeTitle))
                            .dynamicTypeSize(...DynamicTypeSize.large)
                            .monospacedDigit()
                            .foregroundStyle(textColor)
                            .padding(.top, -JimmyDesign.Spacing.lg)
                    }
                    .padding(.bottom, extraSpace)
                    VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                        Text("Top Shows on Apple Podcasts")
                            .font(.jimmy(.footnote))
                        Text(show.title)
                            .font(.jimmy(.largeTitle))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
                        Text(meta)
                            .font(.jimmy(.subheadline))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    .foregroundStyle(textColor)
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Number \(entry.rank) on Apple Podcasts: \(show.title), \(meta)")
            .accessibilityAddTraits(.isButton)

            followButton
        }
        .padding(DiscoverLayout.heroPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height in
            let natural = height - extraSpace
            naturalHeight = natural
        })
        .preference(key: DiscoverFeatureHeightKey.self, value: naturalHeight)
        .onChange(of: minHeight, initial: true) { updateExtraSpace() }
        .onChange(of: naturalHeight) { updateExtraSpace() }
        .background(
            shownBackdrop?.color ?? Color(uiColor: .secondarySystemBackground),
            in: .rect(cornerRadius: DiscoverLayout.heroRadius, style: .continuous)
        )
        .task(id: show.artworkURL) {
            guard artworkColor == nil else { return }
            guard let url = show.artworkURL, let color = await ArtworkColorExtractor.dominantColor(of: url) else {
                sample = nil
                return
            }
            sample = ArtworkContrast(color.resolve(in: EnvironmentValues()))
        }
    }

    private func updateExtraSpace() {
        let needed = max(0, (minHeight - naturalHeight).rounded())
        if abs(needed - extraSpace) >= 1 { extraSpace = needed }
    }

    /// The filled capsule is the card's one action; once followed it becomes an outline.
    private var followButton: some View {
        // Without a sampled color: the label color with the page color on it, like the selected topic chip.
        // White on the system accent measures 3.5:1, under the 4.5:1 floor.
        let fill = shownBackdrop?.text.color ?? Color.primary
        let label = shownBackdrop?.color ?? Color(uiColor: .systemBackground)
        return Button {
            if !isSubscribed && !isProcessing { onFollow() }
        } label: {
            Group {
                if isProcessing {
                    ProgressView().tint(label)
                } else {
                    Label(isSubscribed ? "Following" : "Follow", systemImage: isSubscribed ? "checkmark" : "plus")
                }
            }
            .font(.jimmy(.headline))
            .padding(.horizontal, JimmyDesign.Spacing.xl)
            .frame(minWidth: 120, minHeight: JimmyDesign.minHit + 4)
            .foregroundStyle(isSubscribed ? textColor : label)
            .background {
                if isSubscribed {
                    Capsule().strokeBorder(textColor, lineWidth: 1.5)
                } else {
                    Capsule().fill(fill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isSubscribed || isProcessing)
        .accessibilityLabel(isSubscribed ? "Following \(show.title)" : "Follow \(show.title)")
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

/// All plus every topic in the chart. The selected chip is filled, so the scope never depends on color alone.
struct DiscoverTopicChips: View {
    let topics: [String]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: JimmyDesign.Spacing.sm) {
                chip("All", isSelected: selection == nil) { selection = nil }
                ForEach(topics, id: \.self) { topic in
                    chip(topic, isSelected: selection == topic) { selection = topic }
                }
            }
        }
        .contentMargins(.horizontal, DiscoverLayout.margin, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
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
        .accessibilityLabel(title == "All" ? "All Topics" : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
