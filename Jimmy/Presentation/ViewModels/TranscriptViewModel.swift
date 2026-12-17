import Foundation
import JimmyKit
import Combine
import Observation
import os

/// Syncs current transcript segment to playback position, supports search. Read and written
/// through `AppModel`/`Store` directly; fetching and parsing a transcript file from its URL
/// (SRT/VTT/Podcasting 2.0 JSON) is this view model's own job — the store only persists the
/// already-parsed result.
@MainActor
class TranscriptViewModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "TranscriptViewModel")
    @Published var segments: [TranscriptSegment] = []
    @Published var currentSegment: TranscriptSegment?
    @Published var searchText: String = ""
    @Published var isLoading = false
    @Published var hasTranscript = false

    private let episodeID: UUID

    var filteredSegments: [TranscriptSegment] {
        if searchText.isEmpty { return segments }
        return segments.filter { $0.text.localizedCaseInsensitiveContains(searchText) }
    }

    init(episodeID: UUID) {
        self.episodeID = episodeID
        observePlaybackPosition()
        Task { await loadTranscript() }
    }

    func loadTranscript() async {
        isLoading = true
        if let transcript = await AppModel.current?.transcript(for: episodeID) {
            segments = transcript.segments ?? []
            hasTranscript = !segments.isEmpty
            updateCurrentSegment(for: AppModel.current?.playback?.position ?? 0)
        }
        isLoading = false
    }

    /// `Playback` is `@Observable`, not an `ObservableObject` this Combine-based view model can
    /// subscribe to — track `position` and re-register on every change instead.
    private func observePlaybackPosition() {
        withObservationTracking {
            updateCurrentSegment(for: AppModel.current?.playback?.position ?? 0)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePlaybackPosition()
            }
        }
    }

    private func updateCurrentSegment(for position: TimeInterval) {
        let segment = segments.last { $0.startTime <= position && position < $0.endTime }
        if segment?.startTime != currentSegment?.startTime {
            currentSegment = segment
        }
    }
}
