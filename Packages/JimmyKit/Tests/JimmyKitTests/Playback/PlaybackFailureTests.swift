import AVFoundation
import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct PlaybackFailureTests {
    // MARK: - Reasons

    @Test(arguments: [
        (NSURLErrorNotConnectedToInternet, .offline),
        (NSURLErrorDataNotAllowed, .offline),
        (NSURLErrorInternationalRoamingOff, .offline),
        (NSURLErrorFileDoesNotExist, .notAvailable), // 404
        (NSURLErrorNoPermissionsToReadFile, .notAvailable), // 403
        (NSURLErrorUserAuthenticationRequired, .notAvailable), // 401
        (NSURLErrorResourceUnavailable, .notAvailable), // 410 and 5xx
        (NSURLErrorAppTransportSecurityRequiresSecureConnection, .notAvailable), // http with no https
        (NSURLErrorNetworkConnectionLost, .other),
        (NSURLErrorTimedOut, .other),
        (NSURLErrorCannotFindHost, .other)
    ] as [(Int, PlaybackFailure.Reason)])
    func aURLErrorGivesItsReasonAloneOrUnderAnAVFoundationError(code: Int, expected: PlaybackFailure.Reason) {
        let urlError = NSError(domain: NSURLErrorDomain, code: code)
        #expect(PlaybackFailure.Reason(error: urlError) == expected)
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: urlError])
        #expect(PlaybackFailure.Reason(error: wrapped) == expected)
    }

    @Test func anUnknownOrMissingErrorIsOtherAndAMediaServicesResetHasNoReason() {
        #expect(PlaybackFailure.Reason(error: nil) == .other)
        #expect(PlaybackFailure.Reason(error: NSError(domain: AVFoundationErrorDomain, code: -11828)) == .other)
        #expect(PlaybackFailure.Reason(error: NSError(domain: AVFoundationErrorDomain, code: -11819)) == nil)
    }

    // MARK: - An address that changed since the episode was loaded

    @Test func tryAgainUsesTheNewAddressAtTheSamePositionAndAHealthyItemIsLeftAlone() async {
        let (playback, engine, _) = makeSUT()
        let episode = makeEpisode("A")
        let moved = URL(string: "https://example.com/moved.mp3")
        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateTimeUpdate(30)

        playback.updateAudioURL(moved, for: UUID())
        #expect(playback.currentEpisode == episode)
        playback.updateAudioURL(moved, for: episode.id)
        #expect(playback.isPlaying)
        await playback.pause()
        playback.play()
        #expect(engine.loadedURLs == [episode.audioURL])
        #expect(playback.position == 30)

        await engine.simulateItemFailed(reason: .notAvailable)
        playback.play()
        #expect(engine.loadedURLs == [episode.audioURL, moved])
        #expect(engine.loadedStartPositions.last == 30)
        #expect(playback.failure == nil)
    }

    @Test func tryAgainUsesAnAddressThatAppearedAndKeepsOneThatWentAway() async {
        let (playback, engine, _) = makeSUT()
        let episode = Episode(title: "A", audioURL: nil, duration: 100)
        let failure = PlaybackFailure(episodeID: episode.id, reason: .notAvailable)
        await playback.load(episode: episode, startPlaying: true)
        #expect(playback.failure == failure)

        playback.updateAudioURL(URL(string: "https://example.com/new.mp3"), for: episode.id)
        playback.play()
        #expect(playback.isPlaying)
        #expect(playback.failure == nil)
        #expect(engine.loadedURLs.count == 1)

        // A stored episode that lost its address leaves the last known one to try.
        await engine.simulateItemFailed()
        playback.updateAudioURL(nil, for: episode.id)
        playback.play()
        #expect(playback.failure == nil)
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.count == 2)
    }

    // MARK: - When it is published

    @Test func aFailedPlaySaysWhyAndTryingAgainClearsIt() async {
        let (playback, engine, _) = makeSUT()
        let episode = makeEpisode("A")
        await playback.load(episode: episode, startPlaying: true)
        #expect(playback.failure == nil)

        await engine.simulateItemFailed(reason: .offline)
        #expect(playback.failure == PlaybackFailure(episodeID: episode.id, reason: .offline))

        playback.play()
        #expect(playback.failure == nil)
        #expect(playback.isPlaying)

        await engine.simulateItemFailed(reason: .notAvailable)
        #expect(playback.failure == PlaybackFailure(episodeID: episode.id, reason: .notAvailable))
    }

    @Test func aPausedEpisodeThatFailsStaysQuietUntilPlayFailsToo() async {
        let (playback, engine, _) = makeSUT()
        let episode = makeEpisode("A")
        await playback.load(episode: episode)
        await engine.simulateItemFailed(reason: .notAvailable)
        #expect(playback.failure == nil)

        playback.play()
        await engine.simulateItemFailed(reason: .notAvailable)
        #expect(playback.failure == PlaybackFailure(episodeID: episode.id, reason: .notAvailable))
    }

    @Test func anEpisodeWithNoAudioSaysSoWhenPlayedNotWhenRestored() async {
        let (playback, _, _) = makeSUT()
        let episode = Episode(title: "No audio", audioURL: nil)
        let failure = PlaybackFailure(episodeID: episode.id, reason: .notAvailable)
        await playback.load(episode: episode)
        #expect(playback.failure == nil)
        playback.resumeAfterInterruption()
        #expect(playback.failure == nil)
        playback.play()
        #expect(playback.failure == failure)

        playback.dismissFailure()
        await playback.load(episode: episode, startPlaying: true)
        #expect(playback.failure == failure)
    }

    @Test func closingTheMessageLoadingAnotherEpisodeAndStoppingClearIt() async {
        let (playback, engine, _) = makeSUT()
        let episode = makeEpisode("A")
        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateItemFailed()
        playback.dismissFailure()
        #expect(playback.failure == nil)
        #expect(playback.currentEpisode == episode)

        playback.play()
        await engine.simulateItemFailed()
        #expect(playback.failure != nil)
        await playback.load(episode: makeEpisode("B"))
        #expect(playback.failure == nil)

        playback.play()
        await engine.simulateItemFailed()
        #expect(playback.failure != nil)
        await playback.stop()
        #expect(playback.failure == nil)
    }

    @Test func aFailureWhileANewerPlayIsOnItsWayStaysQuiet() async {
        let (playback, engine, _) = makeSUT()
        await playback.load(episode: makeEpisode("A"), startPlaying: true)
        let next = makeEpisode("B")
        playback.audioAnalysisProvider = { _ in
            await engine.simulateItemFailed(reason: .offline)
            #expect(playback.failure == nil)
            return nil
        }
        await playback.load(episode: next, startPlaying: true)
        #expect(playback.failure == nil)
        #expect(playback.currentEpisode == next)
        #expect(playback.isPlaying)
    }

    @Test func aFailureAfterAutoAdvanceNamesTheNewEpisodeAndDoesNotAdvanceAgain() async {
        let (playback, engine, queue) = makeSUT()
        let first = makeEpisode("First")
        let second = makeEpisode("Second")
        let third = makeEpisode("Third")
        queue.queue = [first, second, third]
        await playback.load(episode: first, startPlaying: true)
        await engine.simulateEndOfItem()
        #expect(playback.currentEpisode == second)

        await engine.simulateItemFailed(reason: .notAvailable)
        #expect(playback.failure == PlaybackFailure(episodeID: second.id, reason: .notAvailable))
        #expect(playback.currentEpisode == second)
        #expect(!playback.isPlaying)
    }

    @Test func playSaysSoWhenTheAudioSessionIsRefusedButAnInterruptionEndingDoesNot() async {
        let (playback, engine, _) = makeSUT()
        let episode = makeEpisode("A")
        await playback.load(episode: episode, startPlaying: true)
        await playback.pause()
        playback.activateAudioSessionForPlayback = { false }

        playback.resumeAfterInterruption()
        #expect(playback.failure == nil)
        #expect(!playback.isPlaying)

        playback.play()
        #expect(playback.failure == PlaybackFailure(episodeID: episode.id, reason: .other))
        #expect(!playback.isPlaying)
        #expect(!engine.isPlaying)

        playback.activateAudioSessionForPlayback = { true }
        playback.resumeAfterInterruption()
        #expect(playback.failure == nil)
        #expect(playback.isPlaying)
    }

    @Test func aRealItemThatCannotLoadPublishesAFailure() async throws {
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        // Port 1 refuses at once, with no server or network involved.
        let episode = Episode(title: "A", audioURL: URL(string: "http://127.0.0.1:1/a.mp3"))
        await playback.load(episode: episode, startPlaying: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while playback.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(playback.failure == PlaybackFailure(episodeID: episode.id, reason: .other))
        #expect(!playback.isPlaying)
    }

    private func makeSUT() -> (Playback, FakePlayerEngine, FakeQueueSource) {
        let engine = FakePlayerEngine()
        let queue = FakeQueueSource()
        return (Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: queue), engine, queue)
    }

    private func makeEpisode(_ title: String) -> Episode {
        Episode(title: title, audioURL: URL(string: "https://example.com/\(title).mp3"), duration: 100)
    }
}
