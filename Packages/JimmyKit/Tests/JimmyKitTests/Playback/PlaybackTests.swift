import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct PlaybackTests {
    private func makeEpisode(duration: TimeInterval? = 1_000) -> Episode {
        Episode(title: "Test Episode", audioURL: URL(string: "https://example.com/audio.mp3"), duration: duration)
    }

    private func makeSUT(
        progressStore: FakeProgressStore = FakeProgressStore(),
        queueSource: FakeQueueSource = FakeQueueSource(),
        clock: FakeClock = FakeClock()
    ) -> (Playback, FakePlayerEngine) {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource, clock: clock)
        return (playback, engine)
    }

    @Test func levelMeteringStaysOnUntilEveryRequestEnds() {
        let (playback, engine) = makeSUT()

        playback.beginLevelMetering()
        playback.beginLevelMetering()
        playback.endLevelMetering()
        #expect(engine.isMeteringLevel)

        playback.endLevelMetering()
        #expect(!engine.isMeteringLevel)

        // An extra end doesn't leave a debt that swallows the next begin.
        playback.endLevelMetering()
        playback.beginLevelMetering()
        #expect(engine.isMeteringLevel)
    }

    @Test func loadingAnEpisodeLoadsItIntoTheEngine() async {
        let (playback, engine) = makeSUT()
        let episode = makeEpisode()

        await playback.load(episode: episode)

        #expect(engine.loadedURLs == [episode.audioURL])
        #expect(playback.currentEpisode == episode)
        #expect(playback.isPlaying == false)
    }

    @Test func restoringPausedAudioDoesNotActivateTheSessionAndPlayActivatesBeforeTheEngine() async {
        let (playback, engine) = makeSUT()
        var activations = 0
        playback.activateAudioSessionForPlayback = {
            #expect(engine.playCallCount == activations)
            activations += 1
            return true
        }
        playback.play()
        await playback.load(episode: makeEpisode(), startPlaying: false)
        #expect(activations == 0)
        #expect(engine.playCallCount == 0)
        #expect(!playback.isPlaying)

        await playback.togglePlayPause()
        #expect(activations == 1)
        #expect(engine.playCallCount == 1)
        #expect(playback.isPlaying)

        await playback.pause()
        await playback.load(episode: makeEpisode(), startPlaying: true)
        #expect(activations == 2)
        #expect(engine.playCallCount == 2)
        #expect(playback.isPlaying)
    }

    @Test func unavailableMediaAndFailedSessionActivationDoNotStartPlayback() async {
        let (playback, engine) = makeSUT()
        var activations = 0
        playback.activateAudioSessionForPlayback = { activations += 1; return false }
        await playback.load(episode: Episode(title: "No audio"), startPlaying: true)
        playback.play()
        #expect(activations == 0)

        await playback.load(episode: makeEpisode(), startPlaying: true)
        #expect(activations == 1)
        #expect(engine.playCallCount == 0)
        #expect(!playback.isPlaying)
    }

    /// `resolveAudioURL` is how `AppModel` substitutes a downloaded episode's local file URL for
    /// its remote one, without `Playback` itself knowing anything about downloads. It's a closure
    /// `Playback` consults on every `load`, not a one-off parameter, so it also applies to loads
    /// `AppModel` doesn't directly call — see `autoAdvanceResolvesTheNextEpisodesURLToo` below.
    @Test func loadingAnEpisodeResolvesItsURLThroughResolveAudioURL() async {
        let (playback, engine) = makeSUT()
        let episode = makeEpisode()
        let localURL = URL(fileURLWithPath: "/tmp/downloaded-episode.mp3")
        playback.resolveAudioURL = { _ in localURL }

        await playback.load(episode: episode)

        #expect(engine.loadedURLs == [localURL])
        #expect(playback.currentEpisode == episode)
    }

    /// CK-254: two quick Play requests whose lookups finish in the opposite order. The later
    /// request decides what plays, whichever load finishes last.
    @Test func theLaterLoadWinsWhenTheEarlierOneFinishesLast() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        let cedar = Episode(title: "Cedar", audioURL: URL(string: "https://example.com/cedar.mp3"), duration: 1_000)
        progressStore.holdLoads(for: birch.id)

        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)
        let cedarApplied = await playback.load(episode: cedar, startPlaying: true)
        progressStore.releaseLoad(for: birch.id)
        let birchApplied = await birchLoad.value

        #expect(cedarApplied)
        #expect(!birchApplied)
        #expect(playback.currentEpisode == cedar)
        #expect(engine.loadedURLs == [cedar.audioURL])
        #expect(playback.isPlaying)
    }

    /// A load still looking up doesn't publish its episode, so progress the playing item reports
    /// meanwhile is saved under the episode the engine actually holds.
    @Test func aPendingLoadLeavesThePlayingEpisodeCurrent() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        progressStore.holdLoads(for: birch.id)

        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)

        #expect(playback.currentEpisode == alder)
        #expect(engine.loadedURLs == [alder.audioURL])
        progressStore.releaseLoad(for: birch.id)
        #expect(await birchLoad.value)
        #expect(playback.currentEpisode == birch)
    }

    /// The playing episode ending while the user's Play is still loading finishes it, but doesn't
    /// auto-advance over that Play.
    @Test func endOfItemDoesNotAutoAdvanceOverAPendingLoad() async {
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let (playback, engine) = makeSUT(progressStore: progressStore, queueSource: queueSource)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        let queued = Episode(title: "Queued", audioURL: URL(string: "https://example.com/queued.mp3"), duration: 1_000)
        let cedar = Episode(title: "Cedar", audioURL: URL(string: "https://example.com/cedar.mp3"), duration: 1_000)
        queueSource.queue = [queued]
        await playback.load(episode: alder, startPlaying: true)
        progressStore.holdLoads(for: cedar.id)

        let cedarLoad = Task { await playback.load(episode: cedar, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: cedar.id)
        await engine.simulateEndOfItem()

        // A flush before Cedar installs leaves Alder's finished row alone.
        await playback.flush()
        #expect(progressStore.stored[alder.id]?.isFinished == true)
        progressStore.releaseLoad(for: cedar.id)

        #expect(await cedarLoad.value)
        #expect(playback.currentEpisode == cedar)
        #expect(engine.loadedURLs == [alder.audioURL, cedar.audioURL])
        #expect(progressStore.stored[alder.id]?.isFinished == true)
    }

    /// A replay of the finished episode that installs while its old end looks up what's next
    /// stays current, even while a newer load is still pending.
    @Test func aStaleEndDoesNotClearAReplayOfTheSameEpisode() async {
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let (playback, engine) = makeSUT(progressStore: progressStore, queueSource: queueSource)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        let queued = Episode(title: "Queued", audioURL: URL(string: "https://example.com/queued.mp3"), duration: 1_000)
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        queueSource.queue = [queued]
        await playback.load(episode: alder, startPlaying: true)
        queueSource.holdsLookup = true

        let ending = Task { await engine.simulateEndOfItem() }
        await queueSource.waitUntilHoldingLookup()
        await playback.load(episode: alder, startPlaying: true)
        progressStore.holdLoads(for: birch.id)
        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)
        queueSource.releaseLookup()
        await ending.value

        #expect(playback.currentEpisode == alder)
        progressStore.releaseLoad(for: birch.id)
        #expect(await birchLoad.value)
        #expect(playback.currentEpisode == birch)
    }

    /// With nothing queued after it, an episode that ends while a newer load is pending still
    /// keeps its finished row: a flush before that load installs can't overwrite it.
    @Test func anEndWithAnEmptyQueueKeepsItsFinishedRowWhileALoadIsPending() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"))
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        await engine.simulateTimeUpdate(300)
        progressStore.holdLoads(for: birch.id)

        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)
        await engine.simulateEndOfItem()
        await playback.flush()

        #expect(progressStore.stored[alder.id]?.isFinished == true)
        progressStore.releaseLoad(for: birch.id)
        #expect(await birchLoad.value)
        #expect(playback.currentEpisode == birch)
    }

    /// Reloading the playing episode keeps a seek made while the reload looked up progress, even
    /// when that seek's save hasn't landed by the time the reload reads progress.
    @Test func aReloadKeepsASeekMadeWhileItLoaded() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        await playback.seek(to: 100)
        progressStore.holdLoads(for: alder.id)

        let reload = Task { await playback.load(episode: alder, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: alder.id)
        progressStore.holdSaves()
        let seek = Task { await playback.seek(to: 200) }
        await progressStore.waitUntilHoldingSaves()
        progressStore.releaseLoad(for: alder.id)

        #expect(await reload.value)
        #expect(progressStore.stored[alder.id]?.position == 100)
        #expect(playback.position == 200)
        #expect(engine.loadedStartPositions.last == 200)
        progressStore.releaseSaves()
        await seek.value
    }

    /// A load that starts while the finished episode looks up what's next, with nothing queued,
    /// doesn't save that episode as unfinished when it flushes.
    @Test func aLoadStartedDuringAnEmptyQueueLookupKeepsTheFinishedRow() async {
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let (playback, engine) = makeSUT(progressStore: progressStore, queueSource: queueSource)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"))
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        await engine.simulateTimeUpdate(300)
        queueSource.holdsLookup = true

        let ending = Task { await engine.simulateEndOfItem() }
        await queueSource.waitUntilHoldingLookup()
        await playback.load(episode: birch, startPlaying: true)
        queueSource.releaseLookup()
        await ending.value

        #expect(progressStore.stored[alder.id]?.isFinished == true)
        #expect(playback.currentEpisode == birch)
    }

    /// A seek made while the end's finished save is on its way reopens the episode, so a later
    /// pause still saves where the listener got to.
    @Test func aSeekDuringTheFinishedSaveKeepsLaterSaves() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        progressStore.holdSaves()

        let ending = Task { await engine.simulateEndOfItem() }
        await progressStore.waitUntilHoldingSaves(1)
        let seek = Task { await playback.seek(to: 200) }
        await progressStore.waitUntilHoldingSaves(2)
        progressStore.releaseSaves()
        await ending.value
        await seek.value
        await engine.simulateTimeUpdate(202)
        await playback.pause()

        #expect(progressStore.stored[alder.id]?.position == 202)
    }

    /// An end after a seek made during a same-episode reload wins: the reload starts the finished
    /// episode over at 0 instead of at the seek.
    @Test func aReloadDropsASeekThatALaterEndReplaced() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        await playback.load(episode: alder, startPlaying: true)
        progressStore.holdLoads(for: alder.id)

        let reload = Task { await playback.load(episode: alder, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: alder.id)
        await playback.seek(to: 999)
        await engine.simulateEndOfItem()
        progressStore.releaseLoad(for: alder.id)

        #expect(await reload.value)
        #expect(playback.position == 0)
        #expect(engine.loadedStartPositions.last == 0)
    }

    /// A finished save that didn't land is saved again by the next flush, once storage recovers.
    @Test func aFlushRetriesAFinishedSaveThatFailed() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"))
        await playback.load(episode: alder, startPlaying: true)
        await engine.simulateTimeUpdate(300)
        await playback.flush()
        progressStore.dropsSaves = true

        await engine.simulateEndOfItem()
        #expect(progressStore.stored[alder.id]?.isFinished == false)
        progressStore.dropsSaves = false
        await playback.flush()

        #expect(progressStore.stored[alder.id]?.isFinished == true)
        #expect(progressStore.stored[alder.id]?.position == 0)
    }

    /// A load a newer one already overtook can't install anything, so it doesn't hold up auto-advance.
    @Test func anOvertakenLoadDoesNotBlockAutoAdvance() async {
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let (playback, engine) = makeSUT(progressStore: progressStore, queueSource: queueSource)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        let queued = Episode(title: "Queued", audioURL: URL(string: "https://example.com/queued.mp3"), duration: 1_000)
        queueSource.queue = [queued]
        progressStore.holdLoads(for: birch.id)

        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)
        await playback.load(episode: alder, startPlaying: true)
        await engine.simulateEndOfItem()

        #expect(playback.currentEpisode == queued)
        progressStore.releaseLoad(for: birch.id)
        #expect(await birchLoad.value == false)
        #expect(playback.currentEpisode == queued)
    }

    /// A Play that completes while the finished episode looks up what's next wins over auto-advance.
    @Test func aLoadDuringTheQueueLookupWinsOverAutoAdvance() async {
        let queueSource = FakeQueueSource()
        let (playback, engine) = makeSUT(queueSource: queueSource)
        let alder = Episode(title: "Alder", audioURL: URL(string: "https://example.com/alder.mp3"), duration: 1_000)
        let queued = Episode(title: "Queued", audioURL: URL(string: "https://example.com/queued.mp3"), duration: 1_000)
        let cedar = Episode(title: "Cedar", audioURL: URL(string: "https://example.com/cedar.mp3"), duration: 1_000)
        queueSource.queue = [queued]
        await playback.load(episode: alder, startPlaying: true)
        queueSource.holdsLookup = true

        let ending = Task { await engine.simulateEndOfItem() }
        await queueSource.waitUntilHoldingLookup()
        await playback.load(episode: cedar, startPlaying: true)
        queueSource.releaseLookup()
        await ending.value

        #expect(playback.currentEpisode == cedar)
        #expect(engine.loadedURLs == [alder.audioURL, cedar.audioURL])
    }

    @Test func stopCancelsALoadStillLookingUp() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        let birch = Episode(title: "Birch", audioURL: URL(string: "https://example.com/birch.mp3"), duration: 1_000)
        progressStore.holdLoads(for: birch.id)

        let birchLoad = Task { await playback.load(episode: birch, startPlaying: true) }
        await progressStore.waitUntilHoldingLoad(for: birch.id)
        await playback.stop()
        progressStore.releaseLoad(for: birch.id)

        #expect(await birchLoad.value == false)
        #expect(playback.currentEpisode == nil)
        #expect(engine.loadedURLs.isEmpty)
    }

    @Test func playStartsTheEngineAndSetsIsPlaying() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode())

        playback.play()

        #expect(engine.playCallCount == 1)
        #expect(playback.isPlaying == true)
    }

    @Test func pauseStopsTheEngineAndClearsIsPlaying() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode(), startPlaying: true)

        await playback.pause()

        #expect(engine.pauseCallCount == 1)
        #expect(playback.isPlaying == false)
    }

    @Test func seekMovesEngineAndPosition() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode())

        await playback.seek(to: 42)

        #expect(engine.seekedTimes == [42])
        #expect(playback.position == 42)
    }

    @Test func seekClampsToZeroAndDuration() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode(duration: 100))

        await playback.seek(to: -10)
        #expect(playback.position == 0)

        await playback.seek(to: 500)
        #expect(playback.position == 100)

        _ = engine
    }

    @Test func skipForwardAndBackwardUseConfiguredIntervals() async {
        let engine = FakePlayerEngine()
        let playback = Playback(
            engine: engine,
            progressStore: FakeProgressStore(),
            queueSource: FakeQueueSource(),
            skipForwardInterval: 30,
            skipBackwardInterval: 10
        )
        await playback.load(episode: makeEpisode(duration: 1_000))
        await playback.seek(to: 100)

        await playback.skipForward()
        #expect(playback.position == 130)

        await playback.skipBackward()
        #expect(playback.position == 120)
    }

    @Test func skipBackwardClampsAtZero() async {
        let (playback, _) = makeSUT()
        await playback.load(episode: makeEpisode())
        await playback.seek(to: 5)

        await playback.skipBackward()

        #expect(playback.position == 0)
    }

    @Test func setRateClampsToConfiguredBounds() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode())

        playback.setRate(10)
        #expect(playback.rate == PlaybackSpeed.max)
        #expect(engine.rate == PlaybackSpeed.max)

        playback.setRate(0.1)
        #expect(playback.rate == PlaybackSpeed.min)

        playback.setRate(1.75)
        #expect(playback.rate == 1.75)
    }

    @Test func timeUpdatesFromTheEngineUpdatePosition() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode())

        await engine.simulateTimeUpdate(17)

        #expect(playback.position == 17)
    }

    @Test func durationBecomesAvailableFromTheEngine() async {
        let (playback, engine) = makeSUT()
        await playback.load(episode: makeEpisode(duration: nil))

        engine.simulateDurationAvailable(321)

        #expect(playback.duration == 321)
    }

    @Test func stopFlushesPositionPausesTheEngineAndClearsCurrentEpisode() async {
        let progressStore = FakeProgressStore()
        let (playback, engine) = makeSUT(progressStore: progressStore)
        await playback.load(episode: makeEpisode(), startPlaying: true)
        await playback.seek(to: 55)

        await playback.stop()

        #expect(engine.pauseCallCount == 1)
        #expect(playback.isPlaying == false)
        #expect(playback.currentEpisode == nil)
        #expect(playback.position == 0)
        #expect(playback.duration == nil)
        #expect(progressStore.savedProgresses.last?.position == 55, "flushed the position before clearing it")
    }

    @Test func seekBumpsSeekCountSoNowPlayingCanResyncElapsedTime() async {
        let (playback, _) = makeSUT()
        await playback.load(episode: makeEpisode())
        #expect(playback.seekCount == 0)

        await playback.seek(to: 10)
        #expect(playback.seekCount == 1)

        await playback.skipForward()
        #expect(playback.seekCount == 2)

        await playback.skipBackward()
        #expect(playback.seekCount == 3)
    }

    /// A sleep timer that elapsed while paused shouldn't immediately re-pause what the user just
    /// resumed — it should only ever pause from a tick that arrives while actually playing.
    @Test func resumingAfterASleepTimerElapsedWhilePausedDoesNotImmediatelyRePause() async {
        let clock = FakeClock()
        let (playback, engine) = makeSUT(clock: clock)
        await playback.load(episode: makeEpisode(), startPlaying: true)
        playback.startSleepTimer(.duration(60))

        await playback.pause()
        clock.advance(by: 120) // elapses the timer while paused

        playback.play()

        #expect(playback.isPlaying == true)
        #expect(playback.sleepTimerMode == nil, "the stale timer is cancelled, not re-triggered")
        #expect(engine.pauseCallCount == 1, "only the explicit pause above — resuming didn't pause again")
    }

    // MARK: - S1: don't seek or save before the item is ready

    @Test func loadDefersTheRestoreSeekUntilTheEngineBecomesReady() async {
        let progressStore = FakeProgressStore()
        let episode = makeEpisode()
        await progressStore.saveProgress(Progress(episodeID: episode.id, position: 120, duration: 1_000))
        let (playback, engine) = makeSUT(progressStore: progressStore)
        engine.becomesReadySlowly = true

        await playback.load(episode: episode, startPlaying: true)

        #expect(playback.position == 120, "Playback's own restored position is known immediately")
        #expect(engine.seekedTimes.isEmpty, "but the engine hasn't seeked there yet — it isn't ready")
        #expect(engine.playCallCount == 0, "and hasn't started playing yet either")

        engine.simulateBecomesReady()

        #expect(engine.seekedTimes == [120])
        #expect(engine.playCallCount == 1)
    }

    @Test func aTimeUpdateBeforeTheEngineIsReadyIsIgnoredAndCannotOverwriteTheSavedPosition() async {
        let progressStore = FakeProgressStore()
        let episode = makeEpisode()
        await progressStore.saveProgress(Progress(episodeID: episode.id, position: 120, duration: 1_000))
        let (playback, engine) = makeSUT(progressStore: progressStore)
        engine.becomesReadySlowly = true

        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateTimeUpdate(0) // a stray pre-ready tick, as a real AVPlayer can emit

        #expect(playback.position == 120, "the stray tick before readiness was ignored")
        #expect(progressStore.savedProgresses.last?.position == 120, "and nothing overwrote the saved position")

        engine.simulateBecomesReady()
        await engine.simulateTimeUpdate(125)

        #expect(playback.position == 125, "a tick after readiness is honored normally")
    }
}

/// `load`'s result: whether that call installed a media item, which is what CarPlay waits for
/// before showing Now Playing. `currentEpisode` naming the episode is not the same thing.
@MainActor
struct PlaybackLoadResultTests {
    private func makeSUT() -> (Playback, FakePlayerEngine) {
        let engine = FakePlayerEngine()
        return (Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource()), engine)
    }

    @Test func loadReportsItInstalledAnItem() async {
        let (playback, engine) = makeSUT()
        let episode = Episode(title: "Playable", audioURL: URL(string: "https://example.com/a.mp3"))

        let installed = await playback.load(episode: episode)

        #expect(installed)
        #expect(engine.loadedURLs == [episode.audioURL])
    }

    @Test func loadWithoutAPlayableURLNamesTheEpisodeButInstallsNothing() async {
        let (playback, engine) = makeSUT()
        let episode = Episode(title: "No audio", audioURL: nil)

        let installed = await playback.load(episode: episode, startPlaying: true)

        #expect(playback.currentEpisode?.id == episode.id)
        #expect(!installed)
        #expect(engine.loadedURLs.isEmpty)
        #expect(!playback.isPlaying)
    }

    @Test func loadReplacedByANewerOneReportsNothingInstalled() async {
        let (playback, engine) = makeSUT()
        let first = Episode(title: "First", audioURL: URL(string: "https://example.com/1.mp3"))
        let second = Episode(title: "Second", audioURL: URL(string: "https://example.com/2.mp3"))
        let gate = LoadGate()
        playback.audioAnalysisProvider = { id in
            if id == first.id { await gate.hold() }
            return nil
        }

        let firstLoad = Task { await playback.load(episode: first) }
        await gate.untilHeld()
        let secondInstalled = await playback.load(episode: second)
        gate.release()
        let firstInstalled = await firstLoad.value

        #expect(secondInstalled)
        #expect(!firstInstalled)
        #expect(engine.loadedURLs == [second.audioURL])
        #expect(playback.currentEpisode?.id == second.id)
    }
}

/// Holds one async call until the test releases it, and lets the test wait until it's held.
@MainActor
private final class LoadGate {
    private var held: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var isHeld = false

    func hold() async {
        isHeld = true
        arrival?.resume()
        arrival = nil
        await withCheckedContinuation { held = $0 }
    }

    func untilHeld() async {
        guard !isHeld else { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}
