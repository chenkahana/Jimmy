import Foundation
import Testing
@testable import JimmyKit

struct StoreAudioAnalysisTests {
    private func makeStore() throws -> Store {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-analysis-\(UUID().uuidString).sqlite")
            .path
        return try Store(path: path)
    }

    @Test func missingAnalysisIsNil() async throws {
        let store = try makeStore()
        #expect(try await store.audioAnalysis(for: UUID()) == nil)
    }

    @Test func savedAnalysisRoundTrips() async throws {
        let store = try makeStore()
        let id = UUID()
        let analysis = AudioAnalysis(
            episodeID: id,
            integratedLUFS: -21.5,
            samplePeak: 0.8,
            silenceRanges: [SilenceRange(start: 1, end: 2), SilenceRange(start: 10.5, end: 11)],
            analyzedAt: Date(timeIntervalSince1970: 1_000)
        )
        try await store.saveAudioAnalysis(analysis)
        let loaded = try #require(try await store.audioAnalysis(for: id))
        #expect(loaded.episodeID == id)
        #expect(loaded.integratedLUFS == -21.5)
        #expect(loaded.samplePeak == 0.8)
        #expect(loaded.silenceRanges == analysis.silenceRanges)
        #expect(abs(loaded.skippableDuration - 1.5) < 0.0001)
    }

    @Test func savingAgainReplacesAndNilLoudnessIsKept() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.saveAudioAnalysis(AudioAnalysis(episodeID: id, integratedLUFS: -20, samplePeak: 0.5, silenceRanges: []))
        try await store.saveAudioAnalysis(AudioAnalysis(episodeID: id, integratedLUFS: nil, samplePeak: 0, silenceRanges: []))
        let loaded = try #require(try await store.audioAnalysis(for: id))
        #expect(loaded.integratedLUFS == nil)
    }

    @Test func deleteRemovesTheRow() async throws {
        let store = try makeStore()
        let id = UUID()
        try await store.saveAudioAnalysis(AudioAnalysis(episodeID: id, integratedLUFS: -20, samplePeak: 0.5, silenceRanges: []))
        try await store.deleteAudioAnalysis(for: id)
        #expect(try await store.audioAnalysis(for: id) == nil)
    }

    @Test func saveLearnedLoudnessCreatesStreamEstimateWithoutClobberingOfflineAnalysis() async throws {
        let store = try makeStore()
        let streamedID = UUID()
        try await store.saveLearnedLoudness(-21.4, for: streamedID)
        let first = try #require(try await store.audioAnalysis(for: streamedID))
        #expect(first.integratedLUFS == -21.4)
        #expect(first.samplePeak == 0)
        #expect(first.silenceRanges.isEmpty)
        #expect(first.isStreamEstimate == true)

        // A newer stream estimate refines the earlier one.
        try await store.saveLearnedLoudness(-20.2, for: streamedID)
        let refined = try #require(try await store.audioAnalysis(for: streamedID))
        #expect(refined.integratedLUFS == -20.2)
        #expect(refined.isStreamEstimate == true)

        // Once an offline analysis exists, a stream estimate must never overwrite it.
        let offline = AudioAnalysis(
            episodeID: streamedID,
            integratedLUFS: -18.5,
            samplePeak: 0.85,
            silenceRanges: [SilenceRange(start: 3, end: 4)]
        )
        #expect(offline.isStreamEstimate == false)
        try await store.saveAudioAnalysis(offline)
        try await store.saveLearnedLoudness(-25.0, for: streamedID)
        let preserved = try #require(try await store.audioAnalysis(for: streamedID))
        #expect(preserved.integratedLUFS == -18.5)
        #expect(preserved.samplePeak == 0.85)
        #expect(preserved.silenceRanges == offline.silenceRanges)
    }
}
