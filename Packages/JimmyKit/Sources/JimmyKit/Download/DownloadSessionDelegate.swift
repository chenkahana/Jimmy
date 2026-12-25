import Foundation

/// Translates `URLSessionDownloadDelegate` callbacks — which arrive off the main actor, on a
/// queue owned by `URLSession` — into plain data, doing the one thing that must happen
/// synchronously (moving the finished file out of the tmp location `URLSession` will delete the
/// moment the callback returns) before handing off to `Downloads` on the main actor.
///
/// `nonisolated` so it opts out of this module's default main-actor isolation: its methods must
/// run on whatever thread `URLSession` calls them on, not hop to the main actor first.
nonisolated final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    struct FinishedDownload: Sendable {
        let episodeID: UUID
        let relativePath: String
        let byteCount: Int64
    }

    private let downloadsDirectory: URL
    private let onProgress: @Sendable (UUID, Double) -> Void
    private let onFinished: @Sendable (FinishedDownload) -> Void
    private let onFailed: @Sendable (UUID, DownloadFailure) -> Void
    private let onBackgroundEventsFinished: @Sendable () -> Void

    init(
        downloadsDirectory: URL,
        onProgress: @escaping @Sendable (UUID, Double) -> Void,
        onFinished: @escaping @Sendable (FinishedDownload) -> Void,
        onFailed: @escaping @Sendable (UUID, DownloadFailure) -> Void,
        onBackgroundEventsFinished: @escaping @Sendable () -> Void
    ) {
        self.downloadsDirectory = downloadsDirectory
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onFailed = onFailed
        self.onBackgroundEventsFinished = onBackgroundEventsFinished
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let episodeID = Self.episodeID(from: downloadTask) else { return }
        // A "not found" page downloads as successfully as an episode does.
        if let response = downloadTask.response as? HTTPURLResponse,
           let failure = DownloadFailure(httpStatus: response.statusCode) {
            onFailed(episodeID, failure)
            return
        }
        let fileName = "\(episodeID.uuidString).mp3"
        let destination = downloadsDirectory.appendingPathComponent(fileName)
        do {
            try Self.prepareDirectory(downloadsDirectory)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            // Must happen synchronously, before this method returns: URLSession deletes the
            // tmp file at `location` right after the delegate callback completes.
            try FileManager.default.moveItem(at: location, to: destination)
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
            onFinished(FinishedDownload(
                episodeID: episodeID,
                relativePath: "Downloads/\(fileName)",
                byteCount: Int64(size)
            ))
        } catch {
            onFailed(episodeID, DownloadFailure(error: error))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let episodeID = Self.episodeID(from: downloadTask), totalBytesExpectedToWrite > 0 else { return }
        onProgress(episodeID, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let episodeID = Self.episodeID(from: task) else { return }
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        onFailed(episodeID, DownloadFailure(error: error))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onBackgroundEventsFinished()
    }

    /// Creates the downloads folder if needed and keeps it out of iCloud and device backups, since
    /// episodes can be downloaded again. Imported audio can't, and lives in a folder of its own.
    static func prepareDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // Better a download that is backed up than none.
        try? directory.setResourceValues(values)
    }

    private static func episodeID(from task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap(UUID.init(uuidString:))
    }
}
