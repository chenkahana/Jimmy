import Foundation
import Observation

/// Downloads episode audio in the background and keeps it in sync with a `DownloadRecords`
/// store, mirroring today's app `DownloadManager` (same `URLSession` background identifier,
/// same `Downloads/<episodeID>.mp3` file naming) so in-flight and existing downloads carry over.
///
/// Collaborators are protocols/injectable values (`DownloadRecords`, `baseDirectory`,
/// `sessionConfiguration`) so this type can be driven by fakes/stubs in tests, with no real
/// filesystem location or background session involved.
@Observable
public final class Downloads {
    /// The identifier today's app's `DownloadManager` already uses; kept so tasks started
    /// before an app update keep running and get reconciled rather than orphaned.
    public static let sessionIdentifier = "com.chenkahana.Jimmy.downloads"

    // MARK: - Observable state

    /// Download progress per episode, 0...1. Absent for episodes with no in-flight download.
    public private(set) var progress: [UUID: Double] = [:]
    /// Lifecycle state per episode, mirroring the persisted `Download.state`.
    public private(set) var states: [UUID: DownloadState] = [:]
    public var onDownloadFinished: ((UUID, URL) -> Void)?

    // MARK: - Collaborators

    private let store: DownloadRecords
    private let baseDirectory: URL
    private var session: URLSession!

    // MARK: - Private state

    private var activeTasks: [UUID: URLSessionDownloadTask] = [:]
    private var recordsByEpisode: [UUID: Download] = [:]
    // Stored and called on `MainActor` only (this class's default isolation): not `@Sendable`,
    // so `UIApplicationDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`
    // (itself `@MainActor`, and not `@Sendable`-annotated by UIKit) can hand its completion
    // handler straight through without a crossing-isolation conversion.
    private var backgroundEventsCompletion: (() -> Void)?
    private var pendingWrite: Task<Void, Never>?
    private var launchReconcile: Task<Void, Never>?
    /// Episodes whose downloads were removed, directly or because the episode left the library.
    /// A completion already en route can still arrive after removal.
    private var deletedEpisodeIDs: Set<UUID> = []

    private var downloadsDirectory: URL {
        baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    public init(
        store: DownloadRecords,
        baseDirectory: URL,
        sessionConfiguration: URLSessionConfiguration = .background(withIdentifier: Downloads.sessionIdentifier)
    ) {
        self.store = store
        self.baseDirectory = baseDirectory

        let downloadsDirectory = baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try? DownloadSessionDelegate.prepareDirectory(downloadsDirectory)
        let delegate = DownloadSessionDelegate(
            downloadsDirectory: downloadsDirectory,
            onProgress: { [weak self] episodeID, fraction in
                Task { @MainActor in self?.progress[episodeID] = fraction }
            },
            onFinished: { [weak self] finished in
                Task { @MainActor in await self?.handleFinished(finished) }
            },
            onFailed: { [weak self] episodeID, failure in
                Task { @MainActor in await self?.handleFailed(episodeID, failure) }
            },
            onBackgroundEventsFinished: { [weak self] in
                Task { @MainActor in self?.completeBackgroundEvents() }
            }
        )
        session = URLSession(configuration: sessionConfiguration, delegate: delegate, delegateQueue: nil)

        // The first entry in the write queue, so every later save or delete waits until the
        // records on disk have been read and reconciled.
        launchReconcile = Task { [weak self] in await self?.reconcileAtLaunch() }
        pendingWrite = launchReconcile
    }

    // MARK: - Public API

    /// Starts (or resumes queuing) a background download for `episode`. A no-op if the episode
    /// has no audio URL, is already downloading, or is already downloaded.
    public func download(_ episode: Episode) {
        guard let url = episode.audioURL else { return }
        guard activeTasks[episode.id] == nil else { return }
        if states[episode.id] == .done { return }
        deletedEpisodeIDs.remove(episode.id)

        let task = session.downloadTask(with: SecureURL.upgraded(url))
        task.taskDescription = episode.id.uuidString
        activeTasks[episode.id] = task
        progress[episode.id] = 0
        states[episode.id] = .downloading

        let record = Download(
            episodeID: episode.id,
            relativePath: Self.relativePath(for: episode.id),
            state: .downloading,
            updatedAt: Date()
        )
        recordsByEpisode[episode.id] = record
        task.resume()
        write { [store] in try? await store.saveDownload(record) }
    }

    /// Cancels an in-flight download and forgets it (no file was ever completed, so there's
    /// nothing to delete from disk — use `delete(_:)` for a completed download).
    public func cancel(_ episodeID: UUID) {
        activeTasks.removeValue(forKey: episodeID)?.cancel()
        progress.removeValue(forKey: episodeID)
        states.removeValue(forKey: episodeID)
        recordsByEpisode.removeValue(forKey: episodeID)
        write { [store] in try? await store.deleteDownload(episodeID) }
    }

    /// Removes a downloaded (or in-flight) episode's file and record.
    public func delete(_ episodeID: UUID) {
        deletedEpisodeIDs.insert(episodeID)
        activeTasks.removeValue(forKey: episodeID)?.cancel()
        if let url = fileURL(for: episodeID) {
            try? FileManager.default.removeItem(at: url)
        }
        progress.removeValue(forKey: episodeID)
        states.removeValue(forKey: episodeID)
        recordsByEpisode.removeValue(forKey: episodeID)
        write { [store] in try? await store.deleteDownload(episodeID) }
    }

    /// Cancels the downloads of episodes just deleted from the library and deletes their files.
    /// `playing`'s file stays, since the player may read it again; the next launch removes it.
    public func removeDownloads(ofDeletedEpisodes episodeIDs: [UUID], playing: UUID? = nil) async {
        deletedEpisodeIDs.formUnion(episodeIDs)
        // Before the reconcile there are no known records or running tasks to remove.
        await launchReconcile?.value
        for episodeID in episodeIDs where deletedEpisodeIDs.contains(episodeID) {
            guard activeTasks[episodeID] != nil || recordsByEpisode[episodeID] != nil else { continue }
            let recordedPath = recordsByEpisode[episodeID]?.relativePath
            cancel(episodeID)
            // Records carried over from the oldest builds can point at imported audio, which can't
            // be downloaded again.
            guard episodeID != playing, recordedPath == Self.relativePath(for: episodeID) else { continue }
            removeFile(of: episodeID)
        }
    }

    private func removeFile(of episodeID: UUID) {
        try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent(Self.relativePath(for: episodeID)))
    }

    /// The on-disk location of `episodeID`'s downloaded file, resolved against `baseDirectory`,
    /// or `nil` if there's no record for it or its file is missing.
    public func fileURL(for episodeID: UUID) -> URL? {
        guard let record = recordsByEpisode[episodeID] else { return nil }
        let url = baseDirectory.appendingPathComponent(record.relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Why `episodeID`'s last download failed, or `nil` if it didn't fail or nothing was reported.
    public func failure(for episodeID: UUID) -> DownloadFailure? {
        recordsByEpisode[episodeID]?.failure
    }

    /// Stores `completion` to be called once the background session's queued delegate callbacks
    /// have all been delivered — wire this up from
    /// `UIApplicationDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    public func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else { return }
        backgroundEventsCompletion = completion
    }

    /// Runs store writes one after another, in call order. Unordered writes let a fast download's
    /// earlier `.downloading` save land after its `.done` one, or a cancel's delete come before
    /// the save it was meant to undo.
    private func write(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pendingWrite
        pendingWrite = Task {
            await previous?.value
            await operation()
        }
    }

    /// Internal, for tests: waits for every store write queued so far.
    func pendingWritesFinished() async {
        await pendingWrite?.value
    }

    // MARK: - Delegate callbacks (already hopped to the main actor)
    //
    // Both wait for the launch reconcile: a background download that ended while the app was closed
    // reports here at once, and the reconcile would then overwrite the result with a plain failure.
    // Internal (not `private`) so tests can deliver a result that early.

    func handleFinished(_ finished: DownloadSessionDelegate.FinishedDownload) async {
        await launchReconcile?.value
        guard !deletedEpisodeIDs.contains(finished.episodeID) else {
            removeFile(of: finished.episodeID)
            return
        }
        activeTasks.removeValue(forKey: finished.episodeID)
        progress[finished.episodeID] = 1
        states[finished.episodeID] = .done
        let record = Download(
            episodeID: finished.episodeID,
            relativePath: finished.relativePath,
            byteCount: finished.byteCount,
            state: .done,
            updatedAt: Date()
        )
        recordsByEpisode[finished.episodeID] = record
        write { [store] in try? await store.saveDownload(record) }
        onDownloadFinished?(finished.episodeID, baseDirectory.appendingPathComponent(finished.relativePath))
    }

    func handleFailed(_ episodeID: UUID, _ failure: DownloadFailure) async {
        await launchReconcile?.value
        // A task that `cancel` or `delete` already dropped reports a cancellation error here; that
        // isn't a failure, and recording one would bring back the record the user just removed.
        // A failure from while the app was closed has no task here, only a record without a reason.
        let awaitsReason = recordsByEpisode[episodeID].map { $0.state != .done && $0.failure == nil } ?? false
        guard activeTasks.removeValue(forKey: episodeID) != nil || awaitsReason else { return }
        states[episodeID] = .failed
        var record = recordsByEpisode[episodeID] ?? Download(
            episodeID: episodeID,
            relativePath: Self.relativePath(for: episodeID),
            state: .failed,
            updatedAt: Date()
        )
        record.state = .failed
        record.failure = failure
        record.updatedAt = Date()
        recordsByEpisode[episodeID] = record
        write { [store] in try? await store.saveDownload(record) }
    }

    /// Internal (not `private`) so tests can simulate `urlSessionDidFinishEvents` firing,
    /// without needing a real background session to deliver it.
    func completeBackgroundEvents() {
        let completion = backgroundEventsCompletion
        backgroundEventsCompletion = nil
        completion?()
    }

    // MARK: - Relaunch reconciliation

    private func reconcileAtLaunch() async {
        guard var existing = try? await store.loadDownloads() else { return }
        // Builds before JimmyKit kept no download records, only `Downloads/<episodeID>.mp3` files.
        // Adopt each one whose episode still exists; the store refuses a record for any other.
        let known = Set(existing.map(\.episodeID))
        for record in legacyFileRecords() where !known.contains(record.episodeID) {
            guard (try? await store.saveDownload(record)) != nil else { continue }
            existing.append(record)
        }
        await removeLeftoverFiles(recorded: Set(existing.map(\.episodeID)))
        for record in existing {
            recordsByEpisode[record.episodeID] = record
            states[record.episodeID] = record.state
        }

        let tasksNow = await allTasks()
        var runningIDs: Set<UUID> = []
        for task in tasksNow {
            guard let episodeID = task.taskDescription.flatMap(UUID.init(uuidString:)) else { continue }
            runningIDs.insert(episodeID)
            // `allTasks()` is a snapshot from before the await: skip a task cancelled since then.
            if let downloadTask = task as? URLSessionDownloadTask, downloadTask.state == .running {
                activeTasks[episodeID] = downloadTask
            }
        }

        let baseDirectory = baseDirectory
        let outcome = DownloadReconciler.reconcile(
            records: existing,
            runningEpisodeIDs: runningIDs,
            fileExists: { record in
                FileManager.default.fileExists(atPath: baseDirectory.appendingPathComponent(record.relativePath).path)
            },
            now: Date()
        )

        for updated in outcome.toSave {
            recordsByEpisode[updated.episodeID] = updated
            states[updated.episodeID] = updated.state
            try? await store.saveDownload(updated)
        }
        for deletedID in outcome.toDelete {
            recordsByEpisode.removeValue(forKey: deletedID)
            states.removeValue(forKey: deletedID)
            try? await store.deleteDownload(deletedID)
        }
    }

    /// A `.done` record for every `<episodeID>.mp3` file in the downloads directory.
    private func legacyFileRecords() -> [Download] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: downloadsDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "mp3",
                  let episodeID = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            else { return nil }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            return Download(
                episodeID: episodeID,
                relativePath: Self.relativePath(for: episodeID),
                byteCount: size.map(Int64.init),
                state: .done,
                updatedAt: Date()
            )
        }
    }

    /// Deletes the files that unfollowing a show left behind in builds that didn't clean up, or when
    /// the app was closed halfway. Only files Jimmy itself named, and only when the store is sure.
    private func removeLeftoverFiles(recorded: Set<UUID>) async {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: downloadsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey]
        )) ?? []
        var candidates: [UUID: URL] = [:]
        for file in files {
            guard let episodeID = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent == "\(episodeID.uuidString).mp3",
                  !recorded.contains(episodeID),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            candidates[episodeID] = file
        }
        guard !candidates.isEmpty,
              let gone = try? await store.episodesGoneFromLibrary(among: Set(candidates.keys)) else { return }
        // A download started since the files were listed owns its file.
        for episodeID in gone where activeTasks[episodeID] == nil && recordsByEpisode[episodeID] == nil {
            guard let file = candidates[episodeID] else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func allTasks() async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                continuation.resume(returning: tasks)
            }
        }
    }

    private static func relativePath(for episodeID: UUID) -> String {
        "Downloads/\(episodeID.uuidString).mp3"
    }
}
