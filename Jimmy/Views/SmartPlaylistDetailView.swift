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

/// Episode list for a selected smart playlist
struct SmartPlaylistDetailView: View {
    @StateObject private var viewModel: SmartPlaylistViewModel

    init(playlistType: SmartPlaylistType) {
        self._viewModel = StateObject(wrappedValue: SmartPlaylistViewModel(playlistType: playlistType))
    }

    var body: some View {
        Group {
            if viewModel.isLoading {
                DelayedProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.episodes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: viewModel.playlistType.icon)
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
            } else {
                List(viewModel.episodes, id: \.episode.id) { ewps in
                    NavigationLink(destination: EpisodeDetailView(episodeWithState: ewps, marksEpisodeSeen: true)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ewps.episode.title)
                                .font(.jimmy(.subheadline))
                                .lineLimit(2)
                                .modifier(EpisodeSeenVisibility(
                                    episodeID: ewps.episode.id, podcastID: ewps.episode.podcastID, enabled: ewps.episode.isNew
                                ))
                            if let date = ewps.episode.publishedDate {
                                Text(date, style: .date)
                                    .font(.jimmy(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(viewModel.playlistType.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.loadEpisodes()
        }
    }
}
