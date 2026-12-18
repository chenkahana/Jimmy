import Foundation
import JimmyKit
import Combine
import Observation
import os

/// ViewModel that tracks chapters and determines the current chapter based on playback position.
/// Read and written through `AppModel`/`Store` directly; fetching the Podcasting 2.0 JSON
/// Chapters file from its URL is this view model's own job — the store only persists the
/// already-parsed result.
@MainActor
class ChapterViewModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "ChapterViewModel")
    @Published var chapters: [Chapter] = []
    @Published var currentChapter: Chapter?
    @Published var isLoading = false

    private let episodeID: UUID

    init(episodeID: UUID) {
        self.episodeID = episodeID
        observePlaybackPosition()
        Task { await loadChapters() }
    }

    func loadChapters() async {
        isLoading = true
        chapters = await AppModel.current?.chapters(for: episodeID) ?? []
        updateCurrentChapter(for: AppModel.current?.playback?.position ?? 0)
        isLoading = false
    }

    /// `Playback` is `@Observable`, not an `ObservableObject` this Combine-based view model can
    /// subscribe to — track `position` and re-register on every change instead.
    private func observePlaybackPosition() {
        withObservationTracking {
            updateCurrentChapter(for: AppModel.current?.playback?.position ?? 0)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePlaybackPosition()
            }
        }
    }

    private func updateCurrentChapter(for position: TimeInterval) {
        let chapter = chapters.last { chapter in
            position >= chapter.start
        }
        if chapter?.start != currentChapter?.start {
            currentChapter = chapter
        }
    }
}
