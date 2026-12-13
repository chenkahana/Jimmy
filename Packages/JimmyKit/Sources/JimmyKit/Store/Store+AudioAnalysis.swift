import Foundation
import GRDB

/// Per-episode results of `AudioAnalyzer`. Additive: a missing row just means "not analyzed yet".
nonisolated extension Store {
    public func audioAnalysis(for episodeID: UUID) async throws -> AudioAnalysis? {
        try await pool.read { db in
            try AudioAnalysis.fetchOne(db, key: episodeID.uuidString)
        }
    }

    public func saveAudioAnalysis(_ analysis: AudioAnalysis) async throws {
        try await pool.write { db in try analysis.save(db) }
    }

    public func saveLearnedLoudness(_ lufs: Double, for episodeID: UUID, at date: Date = Date()) async throws {
        guard lufs.isFinite else { return }
        try await pool.write { db in
            if let existing = try AudioAnalysis.fetchOne(db, key: episodeID.uuidString),
               !existing.isStreamEstimate {
                return
            }
            let estimate = AudioAnalysis(
                episodeID: episodeID,
                integratedLUFS: lufs,
                samplePeak: 0,
                silenceRanges: [],
                analyzedAt: date
            )
            try estimate.save(db)
        }
    }

    public func deleteAudioAnalysis(for episodeID: UUID) async throws {
        try await pool.write { db in
            _ = try AudioAnalysis.deleteOne(db, key: episodeID.uuidString)
        }
    }
}
