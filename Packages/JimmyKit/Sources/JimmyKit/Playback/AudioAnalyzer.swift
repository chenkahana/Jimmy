import Foundation
import AVFoundation

/// The result of `AudioAnalyzer.analyze`, before it is tied to an episode.
public nonisolated struct AudioAnalysisResult: Sendable, Hashable {
    public var integratedLUFS: Double?
    public var samplePeak: Double
    public var silenceRanges: [SilenceRange]
}

public nonisolated enum AudioAnalyzerError: Error, Sendable {
    case noAudioTrack
    case cannotRead
    case unsupportedFormat
}

#if !os(watchOS)
/// Decodes a local audio file once and runs the loudness meter and the silence detector over it.
/// Slow on long episodes (it decodes the whole file), so call it from a background task, never
/// the main actor. Cancelling the calling task stops it between buffers.
public nonisolated enum AudioAnalyzer {
    public static func analyze(fileURL: URL) async throws -> AudioAnalysisResult {
        let asset = AVURLAsset(url: fileURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioAnalyzerError.noAudioTrack
        }
        let descriptions = try await track.load(.formatDescriptions)
        guard let description = descriptions.first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              basic.mSampleRate > 0
        else { throw AudioAnalyzerError.unsupportedFormat }
        let channels = min(2, max(1, Int(basic.mChannelsPerFrame)))
        let sampleRate = basic.mSampleRate

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ])
        guard reader.canAdd(output) else { throw AudioAnalyzerError.cannotRead }
        reader.add(output)
        guard reader.startReading() else { throw AudioAnalyzerError.cannotRead }

        var meter = LoudnessMeter(sampleRate: sampleRate, channelCount: channels)
        var silence = SilenceDetector(sampleRate: sampleRate)
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            // One scratch buffer for the whole file: it only grows.
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!
                )
            }
            guard status == kCMBlockBufferNoErr else { throw AudioAnalyzerError.cannotRead }
            samples.withUnsafeBufferPointer { all in
                let filled = UnsafeBufferPointer(rebasing: all[..<count])
                meter.process(interleaved: filled)
                silence.process(interleaved: filled, channelCount: channels)
            }
        }
        guard reader.status == .completed else { throw AudioAnalyzerError.cannotRead }
        return AudioAnalysisResult(
            integratedLUFS: meter.integratedLUFS,
            samplePeak: Double(meter.samplePeak),
            silenceRanges: silence.finish()
        )
    }
}
#endif
