import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct FinishedAndAdvanceTests {
    private func makeEpisode(title: String, duration: TimeInterval? = 1_000) -> Episode {
        Episode(title: title, audioURL: URL(string: "https://example.com/\(title).mp3"), duration: duration)
    }

    @Test func crossingNinetyFivePercentMarksProgressFinished() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: FakeQueueSource())
        await playback.load(episode: makeEpisode(title: "A", duration: 1_000))

        await playback.seek(to: 949)
        #expect(progressStore.savedProgresses.last?.isFinished == false)

        await playback.seek(to: 950)
        #expect(progressStore.savedProgresses.last?.isFinished == true)
    }

    @Test func endOfItemMarksFinishedRemovesFromQueueAndAdvances() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let episodeA = makeEpisode(title: "A")
        let episodeB = makeEpisode(title: "B")
        queueSource.queue = [episodeB]

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        await playback.load(episode: episodeA, startPlaying: true)

        await engine.simulateEndOfItem()

        #expect(queueSource.removedIDs == [episodeA.id])
        // Exactly one save for A: `load(episodeB)`'s own initial `flush()` must not re-persist (and
        // un-finish) episode A behind the finish save above, which is what made this a `.last`
        // check instead of `.first` — a regression `load(next)`'s flush used to cause whenever
        // `position` hadn't caught up to `duration` yet (e.g. right here, where it's still 0).
        let savesForA = progressStore.savedProgresses.filter { $0.episodeID == episodeA.id }
        #expect(savesForA.count == 1)
        #expect(savesForA.last?.isFinished == true)
        #expect(savesForA.last?.position == 0)
        #expect(playback.currentEpisode == episodeB)
        #expect(playback.isPlaying == true)
        #expect(engine.loadedURLs.last == episodeB.audioURL)
    }

    @Test func aNaturalEndSkipsQueueEntriesWithNoMediaWithoutMarkingThemPlayed() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let first = makeEpisode(title: "First")
        let noAudio = Episode(title: "Article only", audioURL: nil)
        let noAudioEither = Episode(title: "Second article", audioURL: nil)
        let next = makeEpisode(title: "Playable")
        queueSource.queue = [first, noAudio, noAudioEither, next]
        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        await playback.load(episode: first, startPlaying: true)

        await engine.simulateEndOfItem()

        #expect(playback.currentEpisode == next)
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.last == next.audioURL)
        #expect(queueSource.removedIDs == [first.id])
        #expect(queueSource.queue == [noAudio, noAudioEither, next])
        #expect(progressStore.savedProgresses.filter(\.isFinished).map(\.episodeID) == [first.id])
    }

    @Test func backgroundHandoffSpansQueueBookkeepingAndSlowStreamRestore() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let a = makeEpisode(title: "A")
        let b = makeEpisode(title: "B")
        queueSource.queue = [b]
        await progressStore.saveProgress(Progress(episodeID: b.id, position: 24, duration: 1_000))
        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        var begins = 0
        var releases = 0
        playback.beginNaturalQueueHandoff = {
            begins += 1
            #expect(queueSource.removedIDs.isEmpty)
            #expect(engine.loadedURLs.last == a.audioURL)
            return { releases += 1 }
        }
        await playback.load(episode: a, startPlaying: true)
        engine.becomesReadySlowly = true
        await engine.simulateEndOfItem()

        #expect(begins == 1)
        #expect(releases == 0)
        #expect(queueSource.removedIDs == [a.id])
        #expect(playback.currentEpisode == b)
        #expect(engine.loadedStartPositions.last == 24)
        #expect(!engine.isReady)
        engine.simulateBecomesReady()
        await engine.simulateTimeUpdate(24.1)
        #expect(releases == 0, "A restore seek is not forward playback")
        await engine.simulateTimeUpdate(25)
        #expect(releases == 1)
        await playback.pause()
        #expect(releases == 1)
    }

    @Test func backgroundHandoffEndsWhenQueueIsEmptyOrActivationFails() async {
        let engine = FakePlayerEngine()
        let queue = FakeQueueSource()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: queue)
        let a = makeEpisode(title: "A")
        let b = makeEpisode(title: "B")
        var releases = 0
        playback.beginNaturalQueueHandoff = { { releases += 1 } }
        await playback.load(episode: a, startPlaying: true)
        await engine.simulateEndOfItem()
        #expect(releases == 1)

        queue.queue = [b]
        await playback.load(episode: a, startPlaying: true)
        playback.activateAudioSessionForPlayback = { false }
        await engine.simulateEndOfItem()
        #expect(playback.currentEpisode == b)
        #expect(!playback.isPlaying)
        #expect(releases == 2)
    }

    @Test func backgroundHandoffEndsOnPauseOrAnExplicitLoad() async {
        let engine = FakePlayerEngine()
        let queue = FakeQueueSource()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: queue)
        let a = makeEpisode(title: "A")
        let b = makeEpisode(title: "B")
        let c = makeEpisode(title: "C")
        var releases = 0
        playback.beginNaturalQueueHandoff = { { releases += 1 } }
        for usePause in [true, false] {
            queue.queue = [b]
            await playback.load(episode: a, startPlaying: true)
            await engine.simulateEndOfItem()
            let beforeCancel = releases
            if usePause {
                await playback.pause()
            } else {
                await playback.load(episode: c, startPlaying: true)
            }
            #expect(releases == beforeCancel + 1)
        }
        #expect(releases == 2)
    }

    @Test func endOfEpisodeSleepTimerDoesNotRequestBackgroundHandoff() async {
        let engine = FakePlayerEngine()
        let queue = FakeQueueSource()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: queue)
        let a = makeEpisode(title: "A")
        queue.queue = [makeEpisode(title: "B")]
        var begins = 0
        playback.beginNaturalQueueHandoff = { begins += 1; return {} }
        await playback.load(episode: a, startPlaying: true)
        playback.startSleepTimer(.endOfEpisode)
        await engine.simulateEndOfItem()
        #expect(begins == 0)
        #expect(playback.currentEpisode == a)
        #expect(!playback.isPlaying)
    }

    /// F1: auto-advance must resolve the next episode's URL the same way a direct `load` does —
    /// not just the episode `AppModel.play` was called with directly.
    @Test func autoAdvanceOnFinishResolvesTheNextEpisodesURLToo() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let episodeA = makeEpisode(title: "A")
        let episodeB = makeEpisode(title: "B")
        queueSource.queue = [episodeB]
        let downloadedURLForB = URL(fileURLWithPath: "/tmp/B-downloaded.mp3")

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        playback.resolveAudioURL = { $0.id == episodeB.id ? downloadedURLForB : $0.audioURL }
        await playback.load(episode: episodeA, startPlaying: true)

        await engine.simulateEndOfItem()

        #expect(engine.loadedURLs.last == downloadedURLForB)
    }

    /// F5: a finished episode's id is reported even when there's no next episode to advance to, so
    /// `AppModel` can clear `lastPlayingEpisodeID` right away instead of it still pointing at an
    /// episode that's already done.
    @Test func onEpisodeFinishedFiresForTheFinishedEpisodeEvenWithoutANextEpisode() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let episodeA = makeEpisode(title: "A")

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: FakeQueueSource())
        var finishedIDs: [UUID] = []
        playback.onEpisodeFinished = { finishedIDs.append($0) }
        await playback.load(episode: episodeA, startPlaying: true)

        await engine.simulateEndOfItem()

        #expect(finishedIDs == [episodeA.id])
    }

    @Test func endOfItemWithEmptyQueuePausesAndKeepsCurrentEpisode() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let episodeA = makeEpisode(title: "A")

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        await playback.load(episode: episodeA, startPlaying: true)

        await engine.simulateEndOfItem()

        #expect(queueSource.removedIDs == [episodeA.id])
        #expect(playback.currentEpisode == episodeA)
        #expect(playback.isPlaying == false)
    }

    @Test func advanceToNextEpisodeMovesOnWithoutMarkingFinished() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let episodeA = makeEpisode(title: "A")
        let episodeB = makeEpisode(title: "B")
        queueSource.queue = [episodeB]

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        await playback.load(episode: episodeA, startPlaying: true)

        await playback.advanceToNextEpisode()

        #expect(playback.currentEpisode == episodeB)
        #expect(queueSource.removedIDs.isEmpty)
        #expect(progressStore.savedProgresses.contains { $0.episodeID == episodeA.id && $0.isFinished } == false)
    }

    /// F1: the remote "next track" command's `advanceToNextEpisode` must also resolve the next
    /// episode's URL, exactly like a direct `load` — it's the same resolver, not a special case.
    @Test func advanceToNextEpisodeResolvesItsURLToo() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let queueSource = FakeQueueSource()
        let episodeA = makeEpisode(title: "A")
        let episodeB = makeEpisode(title: "B")
        queueSource.queue = [episodeB]
        let downloadedURLForB = URL(fileURLWithPath: "/tmp/B-downloaded.mp3")

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: queueSource)
        playback.resolveAudioURL = { $0.id == episodeB.id ? downloadedURLForB : $0.audioURL }
        await playback.load(episode: episodeA, startPlaying: true)

        await playback.advanceToNextEpisode()

        #expect(engine.loadedURLs.last == downloadedURLForB)
    }

    /// F2: an episode the legacy "played" flag was set on (what `v24_resync_progress` backfills
    /// into `isFinished`) still has its real last-known position saved alongside it — unlike a
    /// true finish, which always zeroes `position` (see the test below). Resuming it must pick up
    /// where it left off, not restart at 0:00.
    @Test func legacyPlayedEpisodeResumesAtItsSavedPositionInsteadOfRestarting() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let episode = makeEpisode(title: "A")
        await progressStore.saveProgress(Progress(episodeID: episode.id, position: 1_790, duration: 1_800, isFinished: true))

        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: FakeQueueSource())
        await playback.load(episode: episode)

        #expect(playback.position == 1_790)
    }

    /// F2: only an episode that actually just finished starts over — because `finishCurrentEpisode`
    /// is what zeroes its saved position, not `load` reacting to `isFinished`.
    @Test func aGenuinelyFinishedEpisodeRestartsAtZeroWhenLoadedAgain() async {
        let engine = FakePlayerEngine()
        let progressStore = FakeProgressStore()
        let episode = makeEpisode(title: "A")
        let playback = Playback(engine: engine, progressStore: progressStore, queueSource: FakeQueueSource())
        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateEndOfItem()

        await playback.load(episode: episode)

        #expect(playback.position == 0)
    }
}
