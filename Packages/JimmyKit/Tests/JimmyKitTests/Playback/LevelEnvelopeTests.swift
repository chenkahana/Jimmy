import Foundation
import Testing
@testable import JimmyKit

struct LevelEnvelopeTests {
    private static let tick: TimeInterval = 1.0 / 30

    private func run(_ envelope: inout LevelEnvelope, rms: Float, seconds: TimeInterval) {
        for _ in 0..<Int(seconds / Self.tick) {
            envelope.update(rms: rms, elapsed: Self.tick)
        }
    }

    @Test func silenceStaysAtRest() {
        var envelope = LevelEnvelope()
        run(&envelope, rms: 0, seconds: 1)
        #expect(envelope.value == 0)
    }

    @Test func risesFastAndFallsSlower() {
        var envelope = LevelEnvelope()
        run(&envelope, rms: 0.1, seconds: 0.1)
        let afterRise = envelope.value
        #expect(afterRise > 0.8)

        run(&envelope, rms: 0, seconds: 0.1)
        let fell = afterRise - envelope.value
        #expect(fell > 0)
        #expect(fell < afterRise * 0.5)
    }

    @Test func quietShowStillReachesFullPulseOnceTheTopAdapts() {
        var envelope = LevelEnvelope()
        // -40 dBFS speech: below the starting top, so the scale sinks to meet it.
        run(&envelope, rms: 0.01, seconds: 0.5)
        #expect(envelope.value > 0.6)
    }

    @Test func ignoresNonFiniteAndZeroElapsed() {
        var envelope = LevelEnvelope()
        envelope.update(rms: .nan, elapsed: Self.tick)
        envelope.update(rms: 0.5, elapsed: 0)
        #expect(envelope.value == 0)
    }
}
