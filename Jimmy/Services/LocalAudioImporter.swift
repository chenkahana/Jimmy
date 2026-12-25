import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation
import JimmyKit
import os

enum LocalAudioImportError: Error, LocalizedError {
    case unsupportedFormat
    case unsupportedOpus
    case fileAccessDenied
    case storeNotReady

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return String(localized: "This file format isn't supported. Share an M4A or MP3 copy instead.")
        case .unsupportedOpus:
            return String(localized: "Jimmy can't play this Opus file on this device. Share an M4A or MP3 copy instead.")
        case .fileAccessDenied:
            return String(localized: "Couldn't access the audio file.")
        case .storeNotReady:
            return String(localized: "The library isn't ready yet.")
        }
    }
}

/// Imports an audio file shared to or opened by the app as an episode of a single, fixed
/// "Imported audio" local show in `AppModel`'s store — copied into the app container with a path
/// stored relative to it, so it never breaks if the container moves between launches.
///
/// Replaces `BulletproofAudioImporter` and `SharedAudioImporter`, which separately juggled
/// per-file show creation/selection, retries, and two overlapping progress models for what the
/// app only ever used as one plain file copy. Also fixes #86 (imported local-file episodes not
/// appearing in the episode list): this show's episodes are ordinary store-backed rows, so
/// `PodcastEpisodeListView` already shows them like any other podcast's.
@MainActor
final class LocalAudioImporter: ObservableObject {
    static let shared = LocalAudioImporter()
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "LocalAudioImporter")

    /// Deterministic (same local feed URL every launch), so repeated imports land on one show.
    static let importedAudioFeedURL = URL(string: "jimmy-local://imported-audio")!
    static let importedAudioPodcastID = FeedIDs.generatePodcastID(from: importedAudioFeedURL)

    private static let supportedExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "ogg"]

    /// Set when a shared/opened file is waiting on the user to name it (presented by
    /// `AppShell`'s `LocalAudioImportView` sheet).
    @Published var pendingURL: URL?
    @Published var isImporting = false
    @Published var sharedFileFailure: LocalAudioImportError?

    private let fileManager = FileManager.default
    private let canDecodeOpus: @Sendable (URL) async -> Bool
    private var latestShare = UUID()

    init(canDecodeOpus: @escaping @Sendable (URL) async -> Bool = LocalOpusProbe.canDecode) {
        self.canDecodeOpus = canDecodeOpus
    }

    /// Present the naming sheet or explain why the file cannot be imported. Check actual sample
    /// decoding for Opus rather than relying on its extension or on a blanket platform claim.
    func handleSharedFile(from url: URL) async {
        let request = UUID()
        latestShare = request
        let failure = await admissionFailure(for: url)
        guard latestShare == request, !Task.isCancelled else { return }
        sharedFileFailure = failure
        if failure == nil { pendingURL = url }
    }

    private func admissionFailure(for url: URL) async -> LocalAudioImportError? {
        let ext = url.pathExtension.lowercased()
        if ext == "opus" { return await canDecodeOpus(url) ? nil : .unsupportedOpus }
        return Self.supportedExtensions.contains(ext) ? nil : .unsupportedFormat
    }

    /// Copies `url` into the app container under the "Imported audio" show and inserts it into
    /// the store as a new episode with that title. Returns the created episode, or `nil` if the
    /// store isn't ready or the copy failed.
    @discardableResult
    func importFile(from url: URL, title: String) async -> JimmyKit.Episode? {
        guard let store = AppModel.current?.readyStore else {
            Self.logger.error("Import failed: \(LocalAudioImportError.storeNotReady.localizedDescription, privacy: .public)")
            return nil
        }

        isImporting = true
        defer { isImporting = false }

        do {
            if let failure = await admissionFailure(for: url) { throw failure }
            let audioURL = try copyIntoContainer(url, title: title)
            let podcast = JimmyKit.Podcast(
                id: Self.importedAudioPodcastID,
                title: String(localized: "Imported audio"),
                cleanTitle: String(localized: "Imported audio"),
                author: String(localized: "Local Files"),
                feedURL: Self.importedAudioFeedURL
            )
            let episode = JimmyKit.Episode(
                id: FeedIDs.generateEpisodeID(
                    feedURL: podcast.feedURL, audioURL: audioURL, title: title, publishedDate: Date()
                ),
                podcastID: podcast.id,
                title: title,
                audioURL: audioURL,
                publishedDate: Date(),
                description: String(localized: "Imported audio file")
            )

            try await store.addLocalEpisode(episode, to: podcast)
            pendingURL = nil
            return episode
        } catch {
            Self.logger.error("Failed to import local audio file: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    /// Copies `url` into `Documents/ImportedAudio/`, disambiguating `title` from any file already
    /// there, and returns a URL with no scheme or host — just the path relative to the app
    /// container — for `AppModel`'s `resolveAudioURL` to resolve back at playback time.
    private func copyIntoContainer(_ url: URL, title: String) throws -> URL {
        guard let documentsDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw LocalAudioImportError.fileAccessDenied
        }
        let showDirectory = documentsDirectory.appendingPathComponent("ImportedAudio", isDirectory: true)
        try fileManager.createDirectory(at: showDirectory, withIntermediateDirectories: true)

        let fileExtension = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        let baseName = sanitize(title)
        var fileName = "\(baseName).\(fileExtension)"
        var suffix = 1
        while fileManager.fileExists(atPath: showDirectory.appendingPathComponent(fileName).path) {
            fileName = "\(baseName) (\(suffix)).\(fileExtension)"
            suffix += 1
        }
        let destinationURL = showDirectory.appendingPathComponent(fileName)

        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        try fileManager.copyItem(at: url, to: destinationURL)

        let relativePath = "ImportedAudio/\(fileName)"
        let encodedPath = relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? relativePath
        guard let relativeURL = URL(string: encodedPath) else {
            throw LocalAudioImportError.fileAccessDenied
        }
        return relativeURL
    }

    private func sanitize(_ name: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/:*?\"<>|")
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalidCharacters)
            .joined(separator: "_")
        return cleaned.isEmpty ? String(localized: "Imported Audio") : cleaned
    }
}

private enum LocalOpusProbe {
    @concurrent static func canDecode(_ url: URL) async -> Bool {
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        do {
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable),
                  let track = try await asset.loadTracks(withMediaType: .audio).first,
                  !Task.isCancelled else { return false }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            guard reader.startReading() else { return false }
            defer { if reader.status == .reading { reader.cancelReading() } }
            guard let samples = output.copyNextSampleBuffer() else { return false }
            return CMSampleBufferGetNumSamples(samples) > 0 && reader.status != .failed
        } catch {
            return false
        }
    }
}
