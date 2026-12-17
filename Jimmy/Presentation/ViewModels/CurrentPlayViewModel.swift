import Foundation
import JimmyKit
import Combine
import Observation

/// ViewModel for CurrentPlay functionality following MVVM patterns
@MainActor
class CurrentPlayViewModel: ObservableObject {
    static let shared = CurrentPlayViewModel()
    
    // MARK: - Published Properties
    /// Mirrors `AppModel.current?.playback.currentEpisode`, converted to the old richer `Episode`
    /// type this view model's callers (e.g. `ExpandedNowPlayingView`) still expect.
    @Published private(set) var currentPlayingEpisode: Episode?

    // MARK: - Initialization
    private init() {
        startObservingPlayback()
    }

    // MARK: - Private Methods
    /// `Playback` is `@Observable`, not an `ObservableObject` this Combine-based view model can
    /// subscribe to — track `currentEpisode` and re-register on every change instead.
    private func startObservingPlayback() {
        withObservationTracking {
            currentPlayingEpisode = AppModel.current?.playback?.currentEpisode?.asLegacyEpisode()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.startObservingPlayback()
            }
        }
    }

    // MARK: - Public Methods
    func getPodcast(for episode: Episode) -> Podcast? {
        AppModel.current?.podcasts.first { $0.id == episode.podcastID }?.asLegacyPodcast()
    }
    
    /// `episode`'s download lifecycle state, `nil` if nothing has ever started downloading it.
    func downloadState(for episode: Episode) -> JimmyKit.DownloadState? {
        AppModel.current?.downloadState(for: episode.id)
    }

    /// `episode`'s download progress (0...1), `nil` while it isn't downloading.
    func downloadProgress(for episode: Episode) -> Double? {
        AppModel.current?.downloads?.progress[episode.id]
    }

    func downloadEpisode(_ episode: Episode) {
        AppModel.current?.download(episode.asPlaybackEpisode())
    }

    func cancelDownload(_ episode: Episode) {
        AppModel.current?.cancelDownload(episode.id)
    }

    func deleteDownload(_ episode: Episode) {
        AppModel.current?.deleteDownload(episode.id)
    }
    
    func playPauseCurrentEpisode() {
        Task { await AppModel.current?.playback?.togglePlayPause() }
    }

    func seek(to time: TimeInterval) {
        Task { await AppModel.current?.playback?.seek(to: time) }
    }
    
    func skipForward() {
        Task { await AppModel.current?.playback?.skipForward() }
    }

    func skipBackward() {
        Task { await AppModel.current?.playback?.skipBackward() }
    }
}
