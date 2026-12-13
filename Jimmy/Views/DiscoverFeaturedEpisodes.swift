import JimmyKit
import SwiftUI

/// Presentation only. The existing reviewed catalog still decides what may appear.
struct DiscoverFeaturedEpisodes: View {
    let section: DiscoverRecommendationAdapter.Section
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var selectedID: DiscoverEpisodeRanker.EpisodeID?

    private let reduceMotionOverride: Bool?
    private let verifiedArtwork: ((DiscoverEpisodeRanker.EpisodeID) -> Image?)?

    init(
        section: DiscoverRecommendationAdapter.Section,
        reduceMotionOverride: Bool? = nil,
        verifiedArtwork: ((DiscoverEpisodeRanker.EpisodeID) -> Image?)? = nil
    ) {
        self.section = section
        self.reduceMotionOverride = reduceMotionOverride
        self.verifiedArtwork = verifiedArtwork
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
                    DiscoverEpisodeFeatureCard(episode: cards[index], shelf: section.shelf, artwork: verifiedArtwork?(cards[index].id))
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

    let artwork: Image?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let artwork, !typeSize.isAccessibilitySize {
                // This slot takes only a reviewed landscape composition, not unknown square artwork.
                Color.clear
                    .aspectRatio(2.15, contentMode: .fit)
                    .overlay {
                        GeometryReader { area in
                            artwork.resizable().scaledToFill()
                                .frame(width: area.size.width, height: area.size.height)
                                .clipped()
                        }
                    }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
                shelfLabel
                    .font(.jimmy(.caption).weight(.semibold))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                Text(episode.title)
                    .font(.jimmy(.title).bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(episode.show)
                    .font(.jimmy(.subheadline).weight(.semibold))
                Text(episode.host)
                    .font(.jimmy(.subheadline))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                if episode.reason != .editorial {
                    reason
                        .font(.jimmy(.footnote))
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                }
                attribution
            }
            .padding(JimmyDesign.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .background(JimmyDesign.Palette.canvasElevated)
        .clipShape(.rect(cornerRadius: JimmyDesign.Radius.xl))
    }

    private var attribution: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) { attributionLinks }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: JimmyDesign.Spacing.lg) { attributionLinks }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) { attributionLinks }
                }
            }
        }
        .font(.jimmy(.footnote))
    }

    @ViewBuilder
    private var attributionLinks: some View {
        Link(destination: episode.sourceURL) {
            Text("Source")
                .underline()
                .hitTarget(alignment: .leading)
        }
        .accessibilityLabel("Episode source")
        Link(destination: episode.licenseURL) {
            Text(episode.licenseTitle)
                .underline()
                .hitTarget(alignment: .leading)
        }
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
