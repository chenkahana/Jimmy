import SwiftUI
import JimmyKit

/// One show in the Library grid: its artwork, then title, author and the number of new episodes.
/// No card around it; the artwork is the only shape.
struct LibraryShowCell: View {
    let podcast: JimmyKit.Podcast
    let newEpisodeCount: Int
    let transitionID: String
    let namespace: Namespace.ID

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            artwork
                .padding(.bottom, 6)

            Text(podcast.title)
                .font(.custom(JimmyDesign.Typography.titleSemiBold, size: 15, relativeTo: .subheadline))
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)

            Text(podcast.author)
                .font(.jimmy(.footnote))
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

            if let updated = ShowUpdatedLabel.text(for: podcast.lastEpisodeDate) {
                Text(updated)
                    .font(.jimmy(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(newEpisodeCount > 0 ? Text("^[\(newEpisodeCount) new episode](inflect: true)") : Text(""))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(.rect)
    }

    private var artwork: some View {
        Color(uiColor: .secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                BulletproofAsyncImage(url: podcast.artworkURL) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.clear
                }
            }
            .clipShape(ArtworkShape())
            .overlay(alignment: .topLeading) { newBadge }
            .matchedTransitionSource(id: transitionID, in: namespace)
            .accessibilityHidden(true)
    }

    /// Solid accent dot (a number pill past one) on the artwork's leading corner. A thin ring keeps it
    /// readable on any cover. It sits on the leading side, so it flips with right-to-left layouts.
    @ViewBuilder
    private var newBadge: some View {
        if let text = ShowUpdatedLabel.badgeText(count: newEpisodeCount) {
            Text(newEpisodeCount > 1 ? text : "")
                .font(.jimmy(.caption2).weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, newEpisodeCount > 1 ? 6 : 0)
                .frame(minWidth: 12, minHeight: 12)
                .background(.tint, in: Capsule())
                .overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 1.5))
                .padding(6)
                .accessibilityHidden(true)
        }
    }

    /// Per show, the episodes published after it was followed, or in the last 7 days, whichever reaches further back, that haven't been started or
    /// finished, or cleared in Settings (`Episode.isNew`). A show's back catalog never counts, so a newly followed
    /// show starts at zero.
    nonisolated static func newEpisodeCounts(
        episodes: [JimmyKit.EpisodeListItem],
        podcasts: [JimmyKit.Podcast],
        now: Date = Date()
    ) -> [UUID: Int] {
        // A show followed or imported just now still shows its last 7 days as new, never the back catalog.
        let recentCutoff = now.addingTimeInterval(-7 * 86_400)
        let followedAt = Dictionary(podcasts.map { ($0.id, $0.createdAt) }, uniquingKeysWith: { first, _ in first })
        var counts: [UUID: Int] = [:]
        for item in episodes {
            guard item.episode.isNew,
                  let podcastID = item.episode.podcastID,
                  let published = item.episode.publishedDate,
                  published > min(followedAt[podcastID] ?? recentCutoff, recentCutoff),
                  item.progress?.isFinished != true,
                  (item.progress?.position ?? 0) == 0 else { continue }
            counts[podcastID, default: 0] += 1
        }
        return counts
    }
}

/// Artwork corners: 0.18 of the side, continuous (`docs/design.md`, Radius).
private nonisolated struct ArtworkShape: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.18, style: .continuous).path(in: rect)
    }
}
