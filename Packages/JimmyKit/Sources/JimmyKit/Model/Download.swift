import Foundation

/// Lifecycle state of a downloaded episode file.
public enum DownloadState: String, Sendable, Hashable, Codable {
    case queued
    case downloading
    case done
    case failed
}

/// Why a download failed, in terms the listener can act on.
public nonisolated enum DownloadFailure: String, Sendable, Hashable, Codable {
    case noSpace
    case offline
    /// The publisher's server doesn't have the file, or won't give it out.
    case notAvailable
    case other
}

/// A downloaded (or in-flight) episode file, stored relative to the app's downloads directory.
public nonisolated struct Download: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID { episodeID }
    public var episodeID: UUID
    /// Path relative to the downloads directory; never an absolute URL, which can move between launches.
    public var relativePath: String
    public var byteCount: Int64?
    public var state: DownloadState
    /// Set only while `state` is `.failed`, and not always then: `nil` when nothing was reported.
    public var failure: DownloadFailure?
    public var updatedAt: Date

    public init(
        episodeID: UUID,
        relativePath: String,
        byteCount: Int64? = nil,
        state: DownloadState = .queued,
        failure: DownloadFailure? = nil,
        updatedAt: Date = Date()
    ) {
        self.episodeID = episodeID
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.state = state
        self.failure = failure
        self.updatedAt = updatedAt
    }
}
