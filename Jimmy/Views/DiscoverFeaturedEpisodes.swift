import JimmyKit
import SwiftUI

/// Presentation only. The existing reviewed catalog still decides what may appear.
struct DiscoverFeaturedEpisodes: View {
    let section: DiscoverRecommendationAdapter.Section
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var selectedID: DiscoverEpisodeRanker.EpisodeID?

    private let reduceMotionOverride: Bool?

    init(section: DiscoverRecommendationAdapter.Section, reduceMotionOverride: Bool? = nil) {
        self.section = section
        self.reduceMotionOverride = reduceMotionOverride
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    private var cards: [DiscoverRecommendationAdapter.Card] {
        DiscoverFeaturePaging.features(from: section.cards)
    }

    var body: some View {
        let cards = cards
        let ids = cards.map(\.id)
        Group {
            if let index = DiscoverFeaturePaging.selection(currentID: selectedID, in: ids) {
                VStack(spacing: 0) {
                    DiscoverEpisodeFeatureCard(episode: cards[index], shelf: section.shelf)
                        .id(cards[index].id)
                        .transition(reduceMotion ? .identity : .opacity)
                        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                            guard let delta = DiscoverFeaturePaging.swipeDelta(
                                horizontal: Double(drag.translation.width), vertical: Double(drag.translation.height),
                                rightToLeft: layoutDirection == .rightToLeft
                            ) else { return }
                            select(DiscoverFeaturePaging.moved(index: index, by: delta, count: cards.count), in: cards)
                        })
                    if cards.count > 1 {
                        HStack(spacing: 0) {
                            ForEach(cards.indices, id: \.self) { page in
                                Button {
                                    select(page, in: cards)
                                } label: {
                                    Capsule()
                                        .fill(page == index ? Color.accentColor : Color.secondary)
                                        .frame(width: page == index ? 24 : 7, height: 7)
                                        .hitTarget()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Feature \(page + 1) of \(cards.count)")
                                .accessibilityAddTraits(page == index ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.vertical, JimmyDesign.Spacing.sm)
            }
        }
        .onChange(of: ids, initial: true) { _, newIDs in
            if let index = DiscoverFeaturePaging.selection(currentID: selectedID, in: newIDs) {
                selectedID = newIDs[index]
            }
        }
    }

    private func select(_ index: Int, in cards: [DiscoverRecommendationAdapter.Card]) {
        let id = cards[index].id
        guard id != selectedID else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { selectedID = id }
    }
}

private struct DiscoverEpisodeFeatureCard: View {
    let episode: DiscoverRecommendationAdapter.Card
    let shelf: DiscoverRecommendationAdapter.Shelf

    var body: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
            artwork
            shelfLabel
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(episode.title)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Hosted by \(episode.host) · \(episode.show)")
                .foregroundStyle(.secondary)
            if episode.reason != .editorial {
                reason
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Link("Episode source", destination: episode.sourceURL)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
            Link(episode.licenseTitle, destination: episode.licenseURL)
                .font(.footnote)
                .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
            Text("Playback and Queue aren’t available from this card yet.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .padding(JimmyDesign.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JimmyDesign.Palette.canvasElevated, in: .rect(cornerRadius: JimmyDesign.Radius.xl))
    }

    private var artwork: some View {
        RoundedRectangle(cornerRadius: JimmyDesign.Radius.lg)
            .fill(.linearGradient(colors: [Color.accentColor.opacity(0.28), JimmyDesign.Palette.fieldFill],
                                  startPoint: .topTrailing, endPoint: .bottomLeading))
            .frame(height: 104)
            .overlay {
                Image(systemName: "waveform")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityHidden(true)
    }

    private var shelfLabel: Text {
        switch shelf {
        case .forYou: Text("For You")
        case .editorial: Text("Editor’s Pick")
        case .topicPilot: Text("TTS and open-source licensing")
        }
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
        case .editorial: Text("Editor’s Pick")
        case .popular: Text("From the episode charts")
        }
    }
}
