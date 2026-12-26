import Foundation
import Testing
@testable import JimmyKit

/// What happens to files on disk when episodes leave the library, and what stays out of backups.
@MainActor
struct DownloadCleanupTests {
    private let baseDirectory: URL
    private var folder: URL { baseDirectory.appendingPathComponent("Downloads", isDirectory: true) }

    init() throws {
        baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadCleanupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    private func makeDownloads(_ store: any DownloadRecords) -> Downloads {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadStubURLProtocol.self]
        return Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: configuration)
    }

    private func path(_ episodeID: UUID) -> String { "Downloads/\(episodeID.uuidString).mp3" }

    private func write(_ relativePath: String) throws -> URL {
        let file = baseDirectory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data([0x1]).write(to: file)
        return file
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private func done(_ episodeID: UUID, at relativePath: String? = nil) -> Download {
        Download(episodeID: episodeID, relativePath: relativePath ?? path(episodeID), state: .done)
    }

    // MARK: - Episodes deleted while the app runs

    @Test func deletedEpisodesLoseTheirFilesAndOthersKeepTheirs() async throws {
        let gone = UUID(), kept = UUID()
        let goneFile = try write(path(gone)), keptFile = try write(path(kept))
        let store = FakeDownloadRecords([done(gone), done(kept)])
        let downloads = makeDownloads(store)

        // Not awaiting the launch reconcile first: an unfollow that early must work too.
        await downloads.removeDownloads(ofDeletedEpisodes: [gone, UUID()])
        await downloads.pendingWritesFinished()

        #expect(!exists(goneFile))
        #expect(downloads.states[gone] == nil)
        #expect(await store.record(for: gone) == nil)
        #expect(exists(keptFile))
        #expect(downloads.states[kept] == .done)
        #expect(await store.record(for: kept)?.state == .done)
    }

    @Test func theFileBeingPlayedStays() async throws {
        let playing = UUID()
        let file = try write(path(playing))
        let downloads = makeDownloads(FakeDownloadRecords([done(playing)]))

        await downloads.removeDownloads(ofDeletedEpisodes: [playing], playing: playing)

        #expect(exists(file))
        #expect(downloads.states[playing] == nil)
    }

    @Test func importedAudioBehindAnOldRecordIsNeverDeleted() async throws {
        let imported = UUID()
        let file = try write("ImportedAudio/Voice memo.mp3")
        let downloads = makeDownloads(FakeDownloadRecords([done(imported, at: "ImportedAudio/Voice memo.mp3")]))

        await downloads.removeDownloads(ofDeletedEpisodes: [imported])

        #expect(exists(file))
        #expect(downloads.states[imported] == nil)
    }

    @Test func aRunningDownloadOfADeletedEpisodeIsCancelled() async throws {
        let store = FakeDownloadRecords()
        let downloads = makeDownloads(store)
        let episode = Episode(title: "E", audioURL: URL(string: "https://example.com/\(UUID().uuidString).mp3"))
        let url = try #require(episode.audioURL)
        DownloadStubURLProtocol.stub(url: url, data: Data(repeating: 1, count: 64))
        defer { DownloadStubURLProtocol.removeStub(url: url) }
        await downloads.pendingWritesFinished()

        downloads.download(episode)
        await downloads.removeDownloads(ofDeletedEpisodes: [episode.id])
        // Past the stub's 0.25 s delay, when an uncancelled download would have landed.
        try await Task.sleep(for: .seconds(0.6))
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episode.id] == nil)
        #expect(await store.record(for: episode.id) == nil)
        #expect(!exists(baseDirectory.appendingPathComponent(path(episode.id))))
    }

    @Test func aDownloadThatLandsAfterItsEpisodeWasDeletedLeavesNoFile() async throws {
        let store = FakeDownloadRecords()
        let downloads = makeDownloads(store)
        let episodeID = UUID()
        await downloads.removeDownloads(ofDeletedEpisodes: [episodeID])
        // The session's own queue had already moved the file when the unfollow ran.
        let file = try write(path(episodeID))

        await downloads.handleFinished(.init(episodeID: episodeID, relativePath: path(episodeID), byteCount: 1))
        await downloads.pendingWritesFinished()

        #expect(!exists(file))
        #expect(downloads.states[episodeID] == nil)
        #expect(await store.record(for: episodeID) == nil)
    }

    @Test func anEpisodeFollowedAgainCanBeDownloadedAgain() async throws {
        let downloads = makeDownloads(FakeDownloadRecords())
        let episode = Episode(title: "E", audioURL: URL(string: "https://example.com/\(UUID().uuidString).mp3"))
        let url = try #require(episode.audioURL)
        DownloadStubURLProtocol.stub(url: url, data: Data([1, 2, 3]))
        defer { DownloadStubURLProtocol.removeStub(url: url) }

        await downloads.removeDownloads(ofDeletedEpisodes: [episode.id])
        downloads.download(episode)
        let deadline = Date().addingTimeInterval(5)
        while downloads.states[episode.id] != .done, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(downloads.fileURL(for: episode.id) != nil)
    }

    // MARK: - Files without an episode at launch

    // A missing episode doesn't prove its show was unfollowed, so these files stay.

    /// The old show list couldn't be read or was empty, so the library is empty but nothing was unfollowed.
    @Test(arguments: ["not json", "[]"])
    func filesAreKeptWhenTheOldShowListImportedNothing(_ showList: String) async throws {
        let database = baseDirectory.appendingPathComponent("jimmy.db").path
        let file = try write(path(UUID()))
        for launch in 1...3 {
            let store = try Store(path: database, legacy: LegacyInput(savedPodcastsData: Data(showList.utf8)))
            await makeDownloads(store).pendingWritesFinished()
            #expect(exists(file), "launch \(launch)")
        }
    }

    @Test func filesAreKeptInANewLibraryOnLaterLaunches() async throws {
        let database = baseDirectory.appendingPathComponent("jimmy.db").path
        let file = try write(path(UUID()))
        for launch in 1...3 {
            await makeDownloads(try Store(path: database)).pendingWritesFinished()
            #expect(exists(file), "launch \(launch)")
        }
    }

    /// A damaged library was reset and only one of its two shows has been followed again so far.
    @Test func filesOfShowsNotYetFollowedAgainAreKept() async throws {
        let store = try Store(path: baseDirectory.appendingPathComponent("jimmy.db").path)
        _ = try write("jimmy.db.broken-1766000000")
        let waiting = try write(path(UUID()))
        _ = try await store.subscribe(
            feedURL: try #require(URL(string: "https://example.com/feed.xml")),
            parsed: ParsedFeed(podcast: .init(title: "Show"), episodes: [Episode(title: "E", audioURL: URL(string: "https://example.com/e.mp3"))])
        )
        await makeDownloads(store).pendingWritesFinished()
        #expect(exists(waiting))
    }

    // MARK: - Backups

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        let fresh = URL(fileURLWithPath: url.path, isDirectory: true)
        return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    @Test func aNewInstallsDownloadsFolderIsLeftOutOfBackups() throws {
        #expect(!exists(folder))
        _ = makeDownloads(FakeDownloadRecords())
        #expect(try isExcludedFromBackup(folder))
    }

    @Test func anExistingInstallsDownloadsFolderIsLeftOutOfBackupsAndImportedAudioIsNot() throws {
        let episodeID = UUID()
        let file = try write(path(episodeID))
        let imported = try write("ImportedAudio/Voice memo.mp3")
        #expect(try !isExcludedFromBackup(folder))

        _ = makeDownloads(FakeDownloadRecords([done(episodeID)]))

        #expect(try isExcludedFromBackup(folder))
        #expect(exists(file))
        #expect(try !isExcludedFromBackup(imported.deletingLastPathComponent()))
        #expect(try !isExcludedFromBackup(baseDirectory))
    }
}
