import SwiftUI

/// The show's artwork as a full-width hero that fades into the page at the top and bottom, then the
/// title, author and Follow, then the description in three lines with More. On a wide page (the open iPhone
/// Duo) the whole square cover sits beside a column of the same title, author, Follow and description.
struct PodcastHeader: View {
    let podcast: Podcast
    let title: String
    let isFollowing: Bool
    let isUpdatingFollow: Bool
    let onFollow: () -> Void
    let onUnfollow: (() -> Void)?
    @Binding var isTitleVisible: Bool
    /// The cover's side when it sits beside the text; `nil` stacks the full-width hero above it.
    var wideArtworkSide: CGFloat?

    @Environment(\.layoutDirection) private var layoutDirection
    @State private var isDescriptionExpanded = false
    @State private var fullDescriptionHeight: CGFloat = 0
    @State private var shownDescriptionHeight: CGFloat = 0

    private var description: String { podcast.description.cleanedDescription }

    var body: some View {
        if let wideArtworkSide {
            HStack(spacing: JimmyDesign.Spacing.xl) {
                cover(side: wideArtworkSide)
                VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
                    titleAndAuthor(alignment: .leading)
                    followButton
                    if !description.isEmpty {
                        descriptionView
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, JimmyDesign.Spacing.xl)
            .padding(.top, JimmyDesign.Spacing.lg)
        } else {
            VStack(spacing: 0) {
                hero

                VStack(spacing: JimmyDesign.Spacing.lg) {
                    titleAndAuthor(alignment: .center)
                    followButton
                }
                .padding(.horizontal, JimmyDesign.Spacing.xl)
                // The title sits on the last, faded stretch of the artwork.
                .padding(.top, -JimmyDesign.Spacing.xxl)

                if !description.isEmpty {
                    descriptionView
                        .padding(JimmyDesign.Spacing.lg)
                }
            }
        }
    }

    private func titleAndAuthor(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: JimmyDesign.Spacing.xs) {
            Text(title)
                .font(.jimmy(.title, weight: .bold))
                // Keep the measured title in layout, but mount its accessible heading only in the expanded state.
                .accessibilityRepresentation {
                    if isTitleVisible {
                        Text(title)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("podcast.title.hero")
                    }
                }
                .onScrollVisibilityChange(threshold: 0.25) { if layoutDirection == .leftToRight { isTitleVisible = $0 } }
                // In a right-to-left list the scroll visibility says hidden from the start, so the height decides.
                .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > $0.size.height * 0.25 } action: {
                    if layoutDirection == .rightToLeft { isTitleVisible = $0 }
                }
            if !podcast.author.isEmpty {
                Text(podcast.author)
                    .font(.jimmy(.body))
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .center)
    }

    /// The whole cover, fitted into a square on a neutral backing so a non-square image is never cropped.
    private func cover(side: CGFloat) -> some View {
        BulletproofAsyncImage(url: podcast.artworkURL, size: CoverSize(points: side)) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Color.clear
        }
        .frame(width: side, height: side)
        .background(JimmyDesign.Palette.fieldFill)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
        .accessibilityHidden(true)
    }

    /// The artwork reaches behind the status bar and navigation bar, fading in from the page at the top
    /// so the bar's buttons stay legible, and out into the page at the bottom.
    private var hero: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 480)
            .overlay {
                BulletproofAsyncImage(url: podcast.artworkURL, size: .full) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    JimmyDesign.Palette.fieldFill
                }
            }
            .clipped()
            .mask {
                LinearGradient(
                    stops: JimmyDesign.Fade.stops(0...0.22, from: 0.25, to: 1)
                        + JimmyDesign.Fade.stops(0.6...1, from: 1, to: 0),
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var followButton: some View {
        if isFollowing {
            Button("Following", systemImage: "checkmark") { onUnfollow?() }
                .buttonStyle(.glass)
                .disabled(onUnfollow == nil)
                .accessibilityHint(onUnfollow == nil ? "" : "Unfollows the show")
        } else {
            Button(action: onFollow) {
                if isUpdatingFollow {
                    ProgressView()
                } else {
                    Label("Follow", systemImage: "plus")
                }
            }
            .buttonStyle(.glassProminent)
            .jimmyProminentTint()
            .disabled(isUpdatingFollow)
        }
    }

    private var descriptionView: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
            Text(description)
                .foregroundStyle(.secondary)
                .lineLimit(isDescriptionExpanded ? nil : 3)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { shownDescriptionHeight = $0 })
                .background {
                    Text(description)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height },
                                          action: { fullDescriptionHeight = $0 })
                }

            if isDescriptionExpanded || fullDescriptionHeight > shownDescriptionHeight + 1 {
                Button(isDescriptionExpanded ? "Less" : "More") { isDescriptionExpanded.toggle() }
                    .buttonStyle(.borderless)
                    .font(.jimmy(.subheadline, weight: .semibold))
                    .foregroundStyle(.primary)
            }
        }
        .font(.jimmy(.subheadline))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
