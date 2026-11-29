import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct SkipSilenceTests {
    private func makePlayback(
        ranges: [SilenceRange],
        enabled: Bool
    ) async -> (Playback, FakePlayerEngine, Episode) {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        playback.silenceRangesProvider = { _ in ranges }
        playback.setSkipSilence(enabled)
        let episode = Episode(title: "Test Episode", audioURL: URL(string: "https://example.com/audio.mp3"), duration: 1_000)
        await playback.load(episode: episode, startPlaying: true)
        return (playback, engine, episode)
    }

    @Test func offByDefault() {
        let playback = Playback(engine: FakePlayerEngine(), progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        #expect(playback.skipSilenceEnabled == false)
        #expect(playback.timeSaved == 0)
    }

    @Test func skipsToTheEndOfARangeAndCountsTheTimeSaved() async {
        let (playback, engine, _) = await makePlayback(ranges: [SilenceRange(start: 10, end: 12)], enabled: true)
        await engine.simulateTimeUpdate(10.5)
        #expect(engine.seekedTimes.last == 12)
        #expect(playback.position == 12)
        #expect(abs(playback.timeSaved - 1.5) < 0.0001)
    }

    @Test func doesNothingWhenSwitchedOff() async {
        let (playback, engine, _) = await makePlayback(ranges: [SilenceRange(start: 10, end: 12)], enabled: false)
        await engine.simulateTimeUpdate(10.5)
        #expect(engine.seekedTimes.isEmpty)
        #expect(playback.position == 10.5)
        #expect(playback.timeSaved == 0)
    }

    @Test func doesNothingOutsideAnyRange() async {
        let (playback, engine, _) = await makePlayback(ranges: [SilenceRange(start: 10, end: 12)], enabled: true)
        await engine.simulateTimeUpdate(9)
        await engine.simulateTimeUpdate(12)
        #expect(engine.seekedTimes.isEmpty)
        #expect(playback.timeSaved == 0)
    }

    @Test func doesNotSkipWhilePaused() async {
        let (playback, engine, _) = await makePlayback(ranges: [SilenceRange(start: 10, end: 12)], enabled: true)
        await playback.pause()
        await engine.simulateTimeUpdate(10.5)
        #expect(engine.seekedTimes.isEmpty)
    }

    @Test func aSkipIsNotAUserSeek() async {
        let (playback, engine, _) = await makePlayback(ranges: [SilenceRange(start: 10, end: 12)], enabled: true)
        let before = playback.seekCount
        await engine.simulateTimeUpdate(10.5)
        #expect(playback.seekCount == before)
    }

    @Test func rangesForAnotherEpisodeAreIgnored() async {
        let (playback, _, _) = await makePlayback(ranges: [], enabled: true)
        playback.setSilenceRanges([SilenceRange(start: 1, end: 2)], for: UUID())
        #expect(playback.silenceRanges.isEmpty)
    }

    @Test func boundaryObserverSkipsSubSecondPausesWithAccurateTimeSaved() async {
        // 0.5 s pause at 10.0...10.5 trimmed by SilenceDetector's 0.12 s padding on each end.
        let subSecondRange = SilenceRange(start: 10.12, end: 10.38)
        let (playback, engine, _) = await makePlayback(ranges: [subSecondRange], enabled: true)
        let seekCountBefore = playback.seekCount

        #expect(engine.skipSilenceConfiguredEnabled == true)
        #expect(engine.configuredSilenceRanges == [subSecondRange])

        await engine.simulateTimeUpdate(10.0)
        #expect(engine.seekedTimes.isEmpty)

        engine.simulateSilenceBoundary(10.12)
        #expect(engine.seekedTimes == [10.38])
        #expect(playback.position == 10.38)
        #expect(abs(playback.timeSaved - 0.26) < 0.0001)
        #expect(playback.seekCount == seekCountBefore)
    }

    @Test func boundarySlightlyBeforeRangeStartStillSkipsWithoutOvercounting() async {
        let range = SilenceRange(start: 10.12, end: 10.38)
        let (playback, engine, _) = await makePlayback(ranges: [range], enabled: true)

        engine.simulateSilenceBoundary(10.11)
        #expect(engine.seekedTimes == [10.38])
        #expect(playback.position == 10.38)
        #expect(abs(playback.timeSaved - 0.26) < 0.0001)
    }

    @Test func guardsAgainstDuplicateBoundaryTriggersAndStaleTicks() async {
        let range = SilenceRange(start: 10.12, end: 10.38)
        let (playback, engine, _) = await makePlayback(ranges: [range], enabled: true)

        engine.simulateSilenceBoundary(10.12)
        // Duplicate boundary and stale periodic tick while seek is still settling.
        engine.simulateSilenceBoundary(10.12)
        await engine.simulateTimeUpdate(10.20)

        #expect(engine.seekedTimes == [10.38])
        #expect(playback.position == 10.38)
        #expect(abs(playback.timeSaved - 0.26) < 0.0001)

        // Once the seek lands, a later scrub back before the range skips again cleanly.
        await engine.simulateTimeUpdate(11.0)
        await playback.seek(to: 9.0)
        engine.simulateSilenceBoundary(10.12)
        #expect(engine.seekedTimes.last == 10.38)
        #expect(abs(playback.timeSaved - 0.52) < 0.0001)
    }

    @Test func ignoresBackwardOrTooShortRanges() async {
        let badRanges = [
            SilenceRange(start: 12.0, end: 10.0),
            SilenceRange(start: 20.0, end: 20.03),
        ]
        let (playback, engine, _) = await makePlayback(ranges: badRanges, enabled: true)

        engine.simulateSilenceBoundary(12.0)
        engine.simulateSilenceBoundary(20.0)
        await engine.simulateTimeUpdate(20.01)

        #expect(engine.seekedTimes.isEmpty)
        #expect(playback.timeSaved == 0)
    }

    @Test func disablingSkipSilenceClearsEngineBoundaryRegistrationImmediately() async {
        let range = SilenceRange(start: 10.12, end: 10.38)
        let (playback, engine, _) = await makePlayback(ranges: [range], enabled: true)
        #expect(engine.skipSilenceConfiguredEnabled == true)

        playback.setSkipSilence(false)
        #expect(engine.skipSilenceConfiguredEnabled == false)

        engine.simulateSilenceBoundary(10.12)
        #expect(engine.seekedTimes.isEmpty)
        #expect(playback.timeSaved == 0)
    }

    @Test func avPlayerEngineRegistersAndImmediatelyRemovesBoundaryObserver() {
        let engine = AVPlayerEngine()
        engine.load(url: URL(fileURLWithPath: "/dev/null"), startPosition: 0)
        #expect(engine.hasBoundaryObserver == false)

        engine.setSilenceRanges([SilenceRange(start: 10.12, end: 10.38)], enabled: true)
        #expect(engine.hasBoundaryObserver == true)

        engine.setSilenceRanges([SilenceRange(start: 10.12, end: 10.38)], enabled: false)
        #expect(engine.hasBoundaryObserver == false)

        // Empty or too-short ranges must never register (and never throw on AVPlayer).
        engine.setSilenceRanges([SilenceRange(start: 1.0, end: 1.02)], enabled: true)
        #expect(engine.hasBoundaryObserver == false)
    }
}
