#if !os(watchOS)
import Foundation
import Testing
@testable import JimmyKit

/// Analyzes synthetic float WAV files and compares against the meter and the detector fed one
/// array per channel.
struct AudioAnalyzerTests {
    @Test(arguments: [1, 2]) func analyzingAFileMatchesMeasuringItsChannels(channelCount: Int) async throws {
        let quiet = [Float](repeating: 0, count: 48_000)
        let left = LoudnessTestSignals.sine(amplitude: 0.1, seconds: 3) + quiet
            + LoudnessTestSignals.sine(amplitude: 0.3, seconds: 2)
        // Only the right channel sounds for the first half of the left one's pause.
        let right = [Float](repeating: 0, count: 48_000 * 3)
            + LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.5)
            + [Float](repeating: 0, count: left.count - 48_000 * 3 - 24_000)
        let channels = channelCount == 1 ? [left] : [left, right]
        let url = try writeFloatWAV(channels)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try await AudioAnalyzer.analyze(fileURL: url)

        var meter = LoudnessMeter(sampleRate: 48_000, channelCount: channelCount)
        meter.process(channels: channels)
        var detector = SilenceDetector(sampleRate: 48_000)
        detector.process(left.indices.map { frame in channels.map { abs($0[frame]) }.max() ?? 0 })
        #expect(result.integratedLUFS == meter.integratedLUFS)
        #expect(result.samplePeak == Double(meter.samplePeak))
        #expect(result.silenceRanges == detector.finish())
        #expect(result.silenceRanges.count == 1)
    }

    private func writeFloatWAV(_ channels: [[Float]]) throws -> URL {
        let frames = channels[0].count
        let byteCount = frames * channels.count * 4
        var data = Data()
        func text(_ field: String) { data.append(contentsOf: field.utf8) }
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + byteCount); text("WAVE")
        text("fmt "); u32(16); u16(3); u16(channels.count); u32(48_000)
        u32(48_000 * channels.count * 4); u16(channels.count * 4); u16(32)
        text("data"); u32(byteCount)
        var interleaved: [Float] = []
        interleaved.reserveCapacity(frames * channels.count)
        for frame in 0..<frames { for channel in channels { interleaved.append(channel[frame]) } }
        interleaved.withUnsafeBytes { data.append(contentsOf: $0) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        try data.write(to: url)
        return url
    }
}
#endif
