from pathlib import Path
source = Path('Packages/JimmyKit/Sources/JimmyKit/Playback/AudioAnalyzer.swift')
original = source.read_text()
# Reuse the production function and its exact loop, not an independently reimplemented analyzer.
text = original[original.index('#if !os(watchOS)'):]
text = text.replace('public nonisolated enum AudioAnalyzer {', 'nonisolated enum TimedAudioAnalyzer {')
text = text.replace('public static func analyze(fileURL: URL) async throws -> AudioAnalysisResult {', '''@concurrent static func analyze(fileURL: URL) async throws -> (AudioAnalysisResult, [String: Double]) {
        var timings: [String: Double] = [:]
        var threadStart: UInt64 = 0
        var wallStart: UInt64 = 0
        var bufferCount = 0
        var pcmBytes = 0
        var frames = 0
        func begin() {
            threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            wallStart = DispatchTime.now().uptimeNanoseconds
        }
        func end(_ phase: String) {
            let wall = DispatchTime.now().uptimeNanoseconds - wallStart
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
            timings[phase + "_wall_ms", default: 0] += Double(wall) / 1e6
            timings[phase + "_caller_cpu_ms", default: 0] += Double(cpu) / 1e6
        }
        let setupWall = DispatchTime.now().uptimeNanoseconds''')
replacements = [
('        var meter = LoudnessMeter', '        timings["setup_wall_ms"] = Double(DispatchTime.now().uptimeNanoseconds - setupWall) / 1e6\n        var meter = LoudnessMeter'),
('        while let buffer = output.copyNextSampleBuffer() {', '''        while true {
            begin()
            let next = output.copyNextSampleBuffer()
            end("decode_read")
            guard let buffer = next else { break }
            bufferCount += 1
            frames += CMSampleBufferGetNumSamples(buffer)'''),
('            let length = CMBlockBufferGetDataLength(block)', '            begin()\n            let length = CMBlockBufferGetDataLength(block)\n            pcmBytes += length'),
('            let (planar, loudest) = split(samples, channels: channels)', '''            end("pcm_allocate_copy")
            begin()
            let (planar, loudest) = split(samples, channels: channels)
            end("deinterleave_peak")
            begin()'''),
('            silence.process(loudest)', '            end("loudness")\n            begin()\n            silence.process(loudest)\n            end("silence")'),
('        return AudioAnalysisResult(', '        begin()\n        let result = AudioAnalysisResult('),
('            silenceRanges: silence.finish()\n        )', '''            silenceRanges: silence.finish()
        )
        end("finalize")
        timings["buffers"] = Double(bufferCount)
        timings["pcm_bytes_across_buffers"] = Double(pcmBytes)
        timings["frames"] = Double(frames)
        timings["sample_rate"] = sampleRate
        timings["channels"] = Double(channels)
        return (result, timings)'''),
]
for before, after in replacements:
    assert text.count(before) == 1, before
    text = text.replace(before, after)
Path('Packages/JimmyKit/Tests/JimmyKitTests/TimedAudioAnalyzer.swift').write_text(
    'import Darwin\nimport Foundation\nimport AVFoundation\n@testable import JimmyKit\n\n' + text)
