import JimmyKit
import SwiftUI

/// Detail for an editorial episode that need not exist in Library. Do not route this through
/// the ordinary detail view: its playback, downloads and Queue actions assume a Store identity.
struct DiscoverEditorialEpisodeDetail: View {
    let card: DiscoverRecommendationAdapter.Card
    let isLoading: Bool
    let play: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.md) {
                Text(card.title)
                    .font(.jimmy(.title).bold())
                    .accessibilityAddTraits(.isHeader)
                Text(card.show).font(.jimmy(.headline))
                Text(card.host).foregroundStyle(JimmyDesign.Palette.mutedText)
                if let duration = card.duration {
                    Text(QueueTimeFormat.duration(duration))
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                }
                Button(action: play) {
                    Label(isLoading ? "Loading Audio" : "Play Episode", systemImage: "play.fill")
                        .hitTarget()
                }
                .buttonStyle(.borderedProminent)
                .jimmyProminentTint()
                .disabled(isLoading)
                .accessibilityIdentifier("discover-editorial-detail-play")
                Link(destination: card.sourceURL) { Text("Episode source").hitTarget(alignment: .leading) }
                Link(destination: card.licenseURL) { Text(card.licenseTitle).hitTarget(alignment: .leading) }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(JimmyDesign.Spacing.lg)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
    }
}
