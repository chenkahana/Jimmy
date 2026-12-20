import JimmyKit
import SwiftUI
import UIKit

/// Presentation only. The existing reviewed catalog still decides what may appear.
struct DiscoverFeaturedEpisodes: View {
    struct Actions {
        let open: () -> Void
        let play: () -> Void
        let follow: () -> Void
        let isLoadingAudio: Bool
        let isFollowing: Bool
        let isUpdatingFollow: Bool
    }

    let section: DiscoverRecommendationAdapter.Section
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedID: DiscoverEpisodeRanker.EpisodeID?

    private let reduceMotionOverride: Bool?
    private let actionsForEpisode: ((DiscoverEpisodeRanker.EpisodeID) -> Actions?)?
    private let verifiedArtwork: ((DiscoverEpisodeRanker.EpisodeID) -> Image?)?

    init(
        section: DiscoverRecommendationAdapter.Section,
        reduceMotionOverride: Bool? = nil,
        verifiedArtwork: ((DiscoverEpisodeRanker.EpisodeID) -> Image?)? = nil,
        actionsForEpisode: ((DiscoverEpisodeRanker.EpisodeID) -> Actions?)? = nil
    ) {
        self.section = section
        self.reduceMotionOverride = reduceMotionOverride
        self.verifiedArtwork = verifiedArtwork
        self.actionsForEpisode = actionsForEpisode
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
                    if cards.count > 1 {
                        featureHeader(in: cards, selection: index)
                    }
                    DiscoverEpisodeFeatureCard(
                        episode: cards[index], inlineShelf: cards.count == 1 ? section.shelf : nil,
                        artwork: verifiedArtwork?(cards[index].id),
                        actions: actionsForEpisode?(cards[index].id),
                        onPageDrag: cards.count > 1 ? { translation in
                            page(after: translation, from: index, in: cards)
                        } : nil
                    )
                        .id(cards[index].id)
                        .transition(reduceMotion ? .identity : .opacity)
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

    /// Keep page controls above the artwork and actions, out of both the detail button and its swipe target.
    private func featureHeader(in cards: [DiscoverRecommendationAdapter.Card], selection: Int) -> some View {
        let label = DiscoverFeatureShelfLabel(shelf: section.shelf)
        let pager = pageButtons(in: cards, selection: selection)
        return Group {
            if typeSize.isAccessibilitySize {
                stackedHeader(label, pager: pager)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: JimmyDesign.Spacing.sm) {
                        label.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        pager
                    }
                    stackedHeader(label, pager: pager)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, JimmyDesign.Spacing.lg)
        .padding(.bottom, JimmyDesign.Spacing.xs)
    }

    private func stackedHeader<Pager: View>(_ label: DiscoverFeatureShelfLabel, pager: Pager) -> some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
            label.fixedSize(horizontal: false, vertical: true)
            pager
        }
    }

    private func pageButtons(in cards: [DiscoverRecommendationAdapter.Card], selection: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(cards.indices, id: \.self) { page in
                Button {
                    select(page, in: cards)
                } label: {
                    Capsule()
                        .fill(page == selection ? Color.accentColor : Color.secondary)
                        .frame(width: page == selection ? 24 : 7, height: 7)
                        .hitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Feature \(page + 1) of \(cards.count)")
                .accessibilityAddTraits(page == selection ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func page(
        after translation: CGPoint, from index: Int, in cards: [DiscoverRecommendationAdapter.Card]
    ) {
        guard let delta = DiscoverFeaturePaging.swipeDelta(
            horizontal: Double(translation.x), vertical: Double(translation.y),
            rightToLeft: layoutDirection == .rightToLeft
        ) else { return }
        select(DiscoverFeaturePaging.moved(index: index, by: delta, count: cards.count), in: cards)
    }

    private func select(_ index: Int, in cards: [DiscoverRecommendationAdapter.Card]) {
        let id = cards[index].id
        guard id != selectedID else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { selectedID = id }
    }
}

private struct DiscoverEpisodeFeatureCard: View {
    let episode: DiscoverRecommendationAdapter.Card
    let inlineShelf: DiscoverRecommendationAdapter.Shelf?

    let artwork: Image?
    let actions: DiscoverFeaturedEpisodes.Actions?
    let onPageDrag: ((CGPoint) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onPageDrag {
                openSurface.gesture(DiscoverFeatureHorizontalPan(onEnded: onPageDrag))
            } else {
                openSurface
            }
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
                if let actions {
                    controls(actions)
                }
                attribution
            }
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.bottom, JimmyDesign.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .background(JimmyDesign.Palette.canvasElevated)
        .clipShape(.rect(cornerRadius: JimmyDesign.Radius.xl))
    }

    @ViewBuilder
    private var openSurface: some View {
        if let actions {
            Button(action: actions.open) { identity }
                .buttonStyle(.plain)
                .accessibilityHint("Opens episode details without playing")
                .accessibilityIdentifier("discover-feature-open")
        } else {
            identity
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !typeSize.isAccessibilitySize {
                Color.clear
                    .aspectRatio(2.6, contentMode: .fit)
                    .overlay {
                        GeometryReader { area in
                            if let artwork {
                                artwork.resizable().scaledToFill()
                                    .frame(width: area.size.width, height: area.size.height)
                                    .clipped()
                            } else {
                                ZStack {
                                    LinearGradient(colors: [Color.accentColor.opacity(0.24), JimmyDesign.Palette.canvasElevated],
                                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                                    Image(systemName: "waveform")
                                        .font(.largeTitle.weight(.light))
                                        .imageScale(.large)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
                if let inlineShelf {
                    DiscoverFeatureShelfLabel(shelf: inlineShelf)
                }
                Text(episode.title)
                    .font(.jimmy(.title).bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(episode.show)
                    .font(.jimmy(.subheadline).weight(.semibold))
                Text(episode.host)
                    .font(.jimmy(.subheadline))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                if let duration = episode.duration {
                    Text(QueueTimeFormat.duration(duration))
                        .font(.jimmy(.footnote))
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                }
                if episode.reason != .editorial {
                    reason
                        .font(.jimmy(.footnote))
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                }
            }
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.vertical, JimmyDesign.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func controls(_ actions: DiscoverFeaturedEpisodes.Actions) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: JimmyDesign.Spacing.md) { actionButtons(actions, intrinsic: true) }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
                actionButtons(actions, intrinsic: false)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(
        _ actions: DiscoverFeaturedEpisodes.Actions, intrinsic: Bool
    ) -> some View {
        Button(action: actions.play) {
            actionLabel(actions.isLoadingAudio ? "Loading Audio" : "Play Episode",
                        systemImage: actions.isLoadingAudio ? "hourglass" : "play.fill", intrinsic: intrinsic)
        }
        .buttonStyle(.borderedProminent)
        .jimmyProminentTint()
        .disabled(actions.isLoadingAudio)
        .accessibilityIdentifier("discover-feature-play")
        Button(action: actions.follow) {
            actionLabel(actions.isUpdatingFollow ? "Following…" : (actions.isFollowing ? "Following" : "Follow Show"),
                        systemImage: actions.isFollowing ? "checkmark" : "plus", intrinsic: intrinsic)
        }
        .buttonStyle(.bordered)
        .disabled(actions.isFollowing || actions.isUpdatingFollow)
        .accessibilityLabel(actions.isFollowing ? "Following \(episode.show)" : "Follow \(episode.show)")
        .accessibilityIdentifier("discover-feature-follow")
    }

    private func actionLabel(_ title: LocalizedStringKey, systemImage: String, intrinsic: Bool) -> some View {
        HStack(spacing: JimmyDesign.Spacing.xs) {
            Image(systemName: systemImage)
                .fixedSize()
                .accessibilityHidden(true)
            // Measure the unwrapped title for the horizontal candidate. Let the stacked candidate
            // use the available width and grow vertically for large type and longer translations.
            Text(title)
                .fixedSize(horizontal: intrinsic, vertical: true)
        }
        .frame(maxWidth: intrinsic ? nil : .infinity, alignment: .leading)
        .hitTarget(alignment: intrinsic ? .center : .leading)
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

/// A local pan competes with Open only on the hero itself. Recognizing before finger-up
/// cancels that touch on the Button, even if the final movement does not change pages.
private struct DiscoverFeatureHorizontalPan: UIGestureRecognizerRepresentable {
    let onEnded: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesEnded = true
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        onEnded(pan.translation(in: pan.view))
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Leave system edge gestures alone in either layout direction.
        private let edgeMargin: CGFloat = 24

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return false }
            let start = touch.location(in: window)
            return start.x > window.bounds.minX + edgeMargin && start.x < window.bounds.maxX - edgeMargin
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let translation = pan.translation(in: pan.view)
            // Fail early for vertical or diagonal intent so the enclosing List can scroll.
            return abs(translation.x) > abs(translation.y) * 1.4
        }
    }
}

private struct DiscoverFeatureShelfLabel: View {
    let shelf: DiscoverRecommendationAdapter.Shelf

    var body: some View {
        shelfLabel
            .font(.jimmy(.caption).weight(.semibold))
            .foregroundStyle(JimmyDesign.Palette.mutedText)
    }

    private var shelfLabel: Text {
        switch shelf {
        case .forYou: Text("For You")
        case .editorial: Text("Editor’s Pick")
        case .topicPilot: Text("TTS and open-source licensing")
        }
    }
}
