import Foundation
import Testing
@testable import JimmyKit

/// Drive real AVPlayer with a deterministic, local PCM asset. This covers the engine boundary,
/// not gestures or audible fidelity (the hosted Now Playing regression covers the former).
@MainActor
struct AVPlayerEngineSeekTests {
    @Test func seekWhilePlayingMovesBothDirectionsAndContinues() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture) }
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        var last: TimeInterval = -1
        engine.onTimeUpdate = { last = $0 }
        engine.load(url: fixture, startPosition: 0)
        engine.play()
        try await waitFor { last >= 0.5 }
        engine.seek(to: 10)
        try await waitFor { (10.5...14).contains(last) }
        engine.seek(to: 3)
        try await waitFor { (3.5...7).contains(last) }
        #expect(engine.currentTime < 8)
    }

    @Test func earlyUserSeekSupersedesRestoreAndDoesNotStartPausedAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture) }
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        var last: TimeInterval = -1
        engine.onTimeUpdate = { last = $0 }
        engine.load(url: fixture, startPosition: 12)
        engine.seek(to: 5)
        try await waitFor { abs(last - 5) <= 0.2 }
        try await Task.sleep(for: .milliseconds(550))
        #expect(abs(engine.currentTime - 5) <= 0.2)
    }

    @Test func naturalEOFAdoptsNextNativeItemWithoutAnotherPlayCall() async throws {
        let first = try makeFixture(seconds: 3)
        let second = try makeFixture()
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        let nextID = UUID()
        var adopted = false
        var elapsedOnSecond: TimeInterval = 0
        engine.onEndOfItem = { [weak engine] in adopted = engine?.adoptAutoAdvancedEpisode(nextID) == true }
        engine.onTimeUpdate = { if adopted { elapsedOnSecond = $0 } }
        engine.load(url: first, startPosition: 0)
        engine.stageNextEpisode(nextID, url: second)
        engine.play()
        try await waitFor { adopted && elapsedOnSecond >= 1 }
        #expect(elapsedOnSecond < 10)
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(predicate(), "AVPlayer did not settle at the requested playback state")
    }

    private func makeFixture(seconds: Int = 20) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        let frames = 8_000 * seconds
        let dataByteCount = frames * 2
        var data = Data()
        func text(_ field: String) { data.append(contentsOf: field.utf8) }
        func u32(_ value: Int) {
            var raw = UInt32(value).littleEndian
            withUnsafeBytes(of: &raw) { data.append(contentsOf: $0) }
        }
        func u16(_ value: Int) {
            var raw = UInt16(value).littleEndian
            withUnsafeBytes(of: &raw) { data.append(contentsOf: $0) }
        }
        text("RIFF"); u32(36 + dataByteCount); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(8_000); u32(16_000); u16(2); u16(16)
        text("data"); u32(dataByteCount)
        data.append(Data(repeating: 0, count: dataByteCount))
        try data.write(to: url)
        return url
    }
}
