import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct DownloadsTests {
    private func makeEpisode(url: URL? = URL(string: "https://example.com/\(UUID().uuidString).mp3")) -> Episode {
        Episode(title: "Test Episode", audioURL: url)
    }

    private func makeTempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func stubbedConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]
        return config
    }

    private func makeSUT(
        initialRecords: [Download] = []
    ) -> (downloads: Downloads, store: FakeDownloadRecords, baseDirectory: URL) {
        let store = FakeDownloadRecords(initialRecords)
        let baseDirectory = makeTempDirectory()
        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())
        return (downloads, store, baseDirectory)
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () async -> Bool) async {
        let start = Date()
        while await !condition() {
            if Date().timeIntervalSince(start) > timeout { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: - Success

    @Test func successfulDownloadRecordsPathAndSizeAndWritesTheFile() async {
        let (downloads, store, baseDirectory) = makeSUT()
        let episode = makeEpisode()
        let data = Data(repeating: 0x42, count: 4_096)
        DownloadStubURLProtocol.stub(url: episode.audioURL!, data: data)
        defer { DownloadStubURLProtocol.removeStub(url: episode.audioURL!) }

        var finishedCallback: (UUID, URL)?
        downloads.onDownloadFinished = { id, url in finishedCallback = (id, url) }

        downloads.download(episode)
        await waitUntil { downloads.states[episode.id] == .done }
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episode.id] == .done)
        #expect(finishedCallback?.0 == episode.id)
        #expect(finishedCallback?.1 == baseDirectory.appendingPathComponent("Downloads/\(episode.id.uuidString).mp3"))
        #expect(downloads.progress[episode.id] == 1)

        let record = await store.record(for: episode.id)
        #expect(record?.state == .done)
        #expect(record?.byteCount == Int64(data.count))
        #expect(record?.relativePath == "Downloads/\(episode.id.uuidString).mp3")

        let fileURL = baseDirectory.appendingPathComponent("Downloads/\(episode.id.uuidString).mp3")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(downloads.fileURL(for: episode.id) == fileURL)
    }

    @Test func aPlainHTTPAddressIsDownloadedOverHTTPS() async {
        let (downloads, _, _) = makeSUT()
        let file = "\(UUID().uuidString).mp3"
        let secure = URL(string: "https://example.com/\(file)")!
        DownloadStubURLProtocol.stub(url: secure, data: Data([1]))
        defer { DownloadStubURLProtocol.removeStub(url: secure) }

        let episode = makeEpisode(url: URL(string: "http://example.com/\(file)"))
        downloads.download(episode)
        await waitUntil { [.done, .failed].contains(downloads.states[episode.id]) }
        #expect(downloads.states[episode.id] == .done)
    }

    // MARK: - Files from builds before download records

    @Test func adoptsADownloadFileThatHasNoRecord() async throws {
        let store = FakeDownloadRecords([])
        let baseDirectory = makeTempDirectory()
        let episodeID = UUID()
        let folder = baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(episodeID.uuidString).mp3")
        try Data(repeating: 0x1, count: 512).write(to: file)
        try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episodeID] == .done)
        #expect(downloads.fileURL(for: episodeID) == file)
        let record = await store.record(for: episodeID)
        #expect(record?.state == .done)
        #expect(record?.byteCount == 512)
        #expect(await store.all().count == 1)
    }

    // MARK: - Failure

    @Test func failedDownloadRecordsFailedState() async {
        let (downloads, store, _) = makeSUT()
        let episode = makeEpisode()
        DownloadStubURLProtocol.stub(url: episode.audioURL!, error: URLError(.notConnectedToInternet))
        defer { DownloadStubURLProtocol.removeStub(url: episode.audioURL!) }

        downloads.download(episode)
        await waitUntil { downloads.states[episode.id] == .failed }
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episode.id] == .failed)
        let record = await store.record(for: episode.id)
        #expect(record?.state == .failed)
    }

    // MARK: - Cancel

    @Test func cancelRemovesStateAndRecordWithoutLeavingAFile() async {
        let (downloads, store, baseDirectory) = makeSUT()
        let episode = makeEpisode()
        // No stub configured; the request will just never resolve during this test.

        downloads.download(episode)
        #expect(downloads.states[episode.id] == .downloading)

        downloads.cancel(episode.id)

        #expect(downloads.states[episode.id] == nil)
        #expect(downloads.progress[episode.id] == nil)
        await downloads.pendingWritesFinished()
        let record = await store.record(for: episode.id)
        #expect(record == nil)

        let fileURL = baseDirectory.appendingPathComponent("Downloads/\(episode.id.uuidString).mp3")
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: - Delete

    @Test func deleteRemovesFileAndRecordAfterCompletion() async throws {
        let (downloads, store, baseDirectory) = makeSUT()
        let episode = makeEpisode()
        await downloads.pendingWritesFinished()
        let relativePath = "Downloads/\(episode.id.uuidString).mp3"
        let fileURL = baseDirectory.appendingPathComponent(relativePath)
        let data = Data(repeating: 0x1, count: 128)
        try data.write(to: fileURL)
        // Deliver completion explicitly. The success integration test already covers URLSession.
        await downloads.handleFinished(.init(episodeID: episode.id, relativePath: relativePath, byteCount: Int64(data.count)))
        await downloads.pendingWritesFinished()
        try #require(await store.record(for: episode.id)?.state == .done)
        try #require(downloads.fileURL(for: episode.id) == fileURL)

        downloads.delete(episode.id)

        #expect(downloads.states[episode.id] == nil)
        #expect(downloads.fileURL(for: episode.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        await downloads.pendingWritesFinished()
        #expect(await store.record(for: episode.id) == nil)
    }

    @Test func aCompletionArrivingAfterDeleteCannotBringTheDownloadBack() async throws {
        let (downloads, store, baseDirectory) = makeSUT()
        let episode = makeEpisode()
        await downloads.pendingWritesFinished()
        downloads.delete(episode.id)
        let relativePath = "Downloads/\(episode.id.uuidString).mp3"
        let fileURL = baseDirectory.appendingPathComponent(relativePath)
        // URLSession moved the temporary file just before delivering its completion.
        try Data([1]).write(to: fileURL)
        await downloads.handleFinished(.init(episodeID: episode.id, relativePath: relativePath, byteCount: 1))
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episode.id] == nil)
        #expect(downloads.fileURL(for: episode.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(await store.record(for: episode.id) == nil)
    }

    // MARK: - fileURL

    @Test func fileURLIsNilWhenThereIsNoRecord() {
        let (downloads, _, _) = makeSUT()
        #expect(downloads.fileURL(for: UUID()) == nil)
    }

    @Test func fileURLIsNilWhenTheRecordedFileIsMissing() async {
        let episodeID = UUID()
        // `.failed` so the relaunch reconciler (tested separately below) leaves this record
        // alone — this test is only about `fileURL` resolving a path to a missing file.
        let record = Download(episodeID: episodeID, relativePath: "Downloads/\(episodeID.uuidString).mp3", state: .failed, updatedAt: Date())
        let store = FakeDownloadRecords([record])
        let baseDirectory = makeTempDirectory()
        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())

        await waitUntil { downloads.states[episodeID] != nil }

        #expect(downloads.fileURL(for: episodeID) == nil)
    }

    // MARK: - Relaunch reconciliation

    @Test func reconcileMarksADanglingDownloadingRecordAsFailed() async {
        let episodeID = UUID()
        let record = Download(episodeID: episodeID, relativePath: "Downloads/\(episodeID.uuidString).mp3", state: .downloading, updatedAt: Date.distantPast)
        let store = FakeDownloadRecords([record])
        let baseDirectory = makeTempDirectory()
        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())

        // Await the reconcile itself rather than polling state: a loaded CI runner could
        // otherwise outrun the 5s polling window and flake (seen on four runs in one day).
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episodeID] == .failed)
        let updated = await store.record(for: episodeID)
        #expect(updated?.state == .failed)
    }

    @Test func reconcileDeletesADoneRecordWhoseFileIsGone() async {
        let episodeID = UUID()
        let record = Download(episodeID: episodeID, relativePath: "Downloads/\(episodeID.uuidString).mp3", state: .done, updatedAt: Date())
        let store = FakeDownloadRecords([record])
        let baseDirectory = makeTempDirectory()
        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())

        // Await the reconcile itself; `states[episodeID]` starts out nil before it runs.
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episodeID] == nil)
        let updated = await store.record(for: episodeID)
        #expect(updated == nil)
    }

    @Test func reconcileLeavesADoneRecordAloneWhenItsFileIsStillThere() async {
        let episodeID = UUID()
        let relativePath = "Downloads/\(episodeID.uuidString).mp3"
        let record = Download(episodeID: episodeID, relativePath: relativePath, state: .done, updatedAt: Date())
        let store = FakeDownloadRecords([record])
        let baseDirectory = makeTempDirectory()
        let downloadsDir = baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: baseDirectory.appendingPathComponent(relativePath).path, contents: Data([0x1]))

        let downloads = Downloads(store: store, baseDirectory: baseDirectory, sessionConfiguration: stubbedConfiguration())

        // Awaiting the reconcile also proves it did not wrongly remove this record.
        await downloads.pendingWritesFinished()

        #expect(downloads.states[episodeID] == .done)
        let stillThere = await store.record(for: episodeID)
        #expect(stillThere != nil)
    }

    // MARK: - Background events

    // The completion runs synchronously on the main actor, so the calls are counted as they happen.
    @Test func backgroundEventsCompletionIsCalledExactlyOnce() {
        let (downloads, _, _) = makeSUT()
        var calls = 0

        downloads.handleBackgroundEvents(identifier: Downloads.sessionIdentifier) { calls += 1 }
        downloads.completeBackgroundEvents()
        downloads.completeBackgroundEvents()

        #expect(calls == 1)
    }

    @Test func backgroundEventsWithAnUnrecognizedIdentifierIsIgnored() {
        let (downloads, _, _) = makeSUT()
        var calls = 0

        downloads.handleBackgroundEvents(identifier: "some.other.session") { calls += 1 }
        downloads.completeBackgroundEvents()

        #expect(calls == 0)
    }
}
