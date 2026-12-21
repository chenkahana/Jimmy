import Darwin
import Foundation
import Testing
@testable import JimmyKit

struct EncodedAudioPhases {
    @Test func separateReadCopiesAndMeters() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["JIMMY_ENCODED_AUDIO_ROOT"])
        for name in ["fixture.wav", "fixture.m4a"] {
            let url = URL(fileURLWithPath: root).appendingPathComponent(name)
            let bytes = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            var rows: [[String: Double]] = []
            var plainRows: [[String: Double]] = []
            for i in 0..<4 {
                let plainWall = DispatchTime.now().uptimeNanoseconds
                let plainCPU = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                let reference = try await AudioAnalyzer.analyze(fileURL: url)
                let plain = ["cpu_ms": Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - plainCPU) / 1e6,
                             "wall_ms": Double(DispatchTime.now().uptimeNanoseconds - plainWall) / 1e6]
                let wall = DispatchTime.now().uptimeNanoseconds
                let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                let (result, phase) = try await TimedAudioAnalyzer.analyze(fileURL: url)
                var metrics = phase
                metrics["instrumented_process_cpu_ms"] = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e6
                metrics["instrumented_wall_ms"] = Double(DispatchTime.now().uptimeNanoseconds - wall) / 1e6
                try #require(reference == result)
                try #require(result.integratedLUFS != nil && !result.silenceRanges.isEmpty)
                try #require((phase["frames"] ?? 0) / (phase["sample_rate"] ?? 1) >= 1_798)
                if i > 0 { rows.append(metrics); plainRows.append(plain) }
            }
            var usage = rusage()
            try #require(getrusage(RUSAGE_SELF, &usage) == 0)
            let result: [String: Any] = ["codec_file": name,"file_bytes": bytes,"measured_passes": rows,
                "unmodified_passes": plainRows,"cumulative_test_process_peak_rss_bytes": usage.ru_maxrss,
                "result_parity": true]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: root).appendingPathComponent(name + ".json"))
            print("JIMMY_AUDIO_PHASES \(name) \(rows.count) measured passes, exact result parity")
        }
    }
}
