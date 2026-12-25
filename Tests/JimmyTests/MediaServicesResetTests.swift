import AVFoundation
@testable import JimmyKit
import XCTest

/// iOS restarting its audio service leaves every player dead. The real notification can't be raised
/// in a test, so a synthetic one goes through the real `AudioSessionController` to a fake engine.
@MainActor
final class MediaServicesResetTests: XCTestCase {
    func testAResetLoadsTheEpisodeAgainAtItsPositionAndWaitsForPlay() async throws {
        let engine = RecordingEngine()
        let playback = Playback(engine: engine, progressStore: NoProgress(), queueSource: NoQueue())
        let controller = AudioSessionController(playback: playback)
        let url = try XCTUnwrap(URL(string: "https://example.com/a.mp3"))
        await playback.load(episode: Episode(title: "A", audioURL: url, duration: 100), startPlaying: true)
        XCTAssertTrue(playback.isPlaying)
        await engine.onTimeUpdate?(42)

        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        try await waitUntil { engine.loads.count == 2 }
        XCTAssertEqual(engine.loads.last?.url, url)
        XCTAssertEqual(engine.loads.last?.position, 42)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertFalse(engine.isPlaying)

        // An interruption that ends afterwards resumes only a session this app still has active.
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        ])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying)

        playback.play()
        XCTAssertTrue(playback.isPlaying)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(engine.loads.count, 2)
        let session = AVAudioSession.sharedInstance()
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.mode, .spokenAudio)

        await playback.stop()
        withExtendedLifetime(controller) {}
    }

    private struct TimedOut: Error {}

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(5)
        while !condition() {
            guard Date.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class RecordingEngine: PlayerEngine {
    // The package leaves async closures `@concurrent`; this target's default would not match it.
    var onTimeUpdate: (@concurrent (TimeInterval) async -> Void)?
    var onSilenceBoundary: ((TimeInterval) -> Void)?
    var onDurationAvailable: ((TimeInterval) -> Void)?
    var onEndOfItem: (@concurrent () async -> Void)?
    var onItemFailed: (@concurrent (TimeInterval?, PlaybackFailure.Reason?) async -> Void)?
    var rate: Float = 1
    var volume: Float = 1
    var volumeBoost = VolumeBoost.off
    var voiceClarity = false
    var isMeteringLevel = false
    var outputLevel: Float = 0
    var measuredLUFS: Double?
    var learnedLUFS: Double?
    var currentTime: TimeInterval = 0
    var duration: TimeInterval?
    private(set) var loads: [(url: URL, position: TimeInterval)] = []
    private(set) var isPlaying = false

    func load(url: URL, startPosition: TimeInterval) {
        loads.append((url, startPosition))
        isPlaying = false
    }

    func play() { isPlaying = true }
    func pause() { isPlaying = false }
    func seek(to time: TimeInterval) {}
    func setSilenceRanges(_ ranges: [SilenceRange], enabled: Bool) {}
}

private struct NoProgress: ProgressStore {
    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? { nil }
    func saveProgress(_ progress: JimmyKit.Progress) async {}
}

private struct NoQueue: QueueSource {
    func episode(after episodeID: UUID?) async -> Episode? { nil }
    func removeFinished(_ episodeID: UUID) async {}
}
