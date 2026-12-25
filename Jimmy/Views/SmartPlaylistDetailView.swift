import JimmyKit
import SwiftUI

/// These are the five rule-based playlists seeded in every library. Each row opens the live
/// rule query rather than a saved copy of the episodes.
struct SmartPlaylistsView: View {
    var body: some View {
        List(SmartPlaylistType.allCases) { playlist in
            NavigationLink {
                SmartPlaylistDetailView(playlistType: playlist)
            } label: {
                Label(playlist.title, systemImage: playlist.icon)
                    .font(.jimmy(.body))
            }
            .accessibilityIdentifier("smart-playlist.\(playlist.id)")
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Smart Playlists")
        .navigationBarTitleDisplayMode(.inline)
        .jimmyThemeCanvas(scrolls: true)
    }
}

/// The episodes a smart playlist selects, kept current: marking one played can take it off the list.
struct SmartPlaylistDetailView: View {
    let playlistType: SmartPlaylistType

    @Environment(AppModel.self) private var appModel
    @State private var episodeIDs: [UUID]?
    @State private var items: [JimmyKit.EpisodeListItem]?
    @State private var openedItem: JimmyKit.EpisodeListItem?

    var body: some View {
        Group {
            if let items {
                if items.isEmpty { emptyPlaylist } else { list(items) }
            } else {
                DelayedProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .jimmyThemeCanvas(scrolls: true)
        .navigationTitle(playlistType.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let store = appModel.readyStore else { return }
            do {
                for try await ids in store.observeEpisodeIDs(matching: playlistType.rule) { episodeIDs = ids }
            } catch {
                // The observation stopped (e.g. the store closed); the list just stops updating.
            }
        }
        .episodeItems(for: episodeIDs, in: $items)
        .navigationDestination(item: $openedItem) { item in
            EpisodeDetailView(episodeWithState: item.asLegacyEpisodeWithPlaybackState(), marksEpisodeSeen: true)
        }
    }

    private func list(_ items: [JimmyKit.EpisodeListItem]) -> some View {
        let podcasts = Dictionary(appModel.podcasts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return List {
            ForEach(items) { item in
                LibraryEpisodeRow(item: item, podcast: item.episode.podcastID.flatMap { podcasts[$0] }) {
                    openedItem = item
                }
                .listRowInsets(.horizontal, JimmyDesign.Spacing.lg)
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.plain)
        .refreshable { await appModel.refreshAll() }
    }

    private var emptyPlaylist: some View {
        VStack(spacing: 12) {
            Image(systemName: playlistType.icon)
                .font(.largeTitle)
                .imageScale(.large)
                .foregroundStyle(.tertiary)
            Text("No episodes")
                .font(.jimmy(.headline))
            Text("Episodes matching this playlist's criteria will appear here")
                .font(.jimmy(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
