import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct DownloadFailureTests {
    // MARK: - Mapping

    @Test(arguments: [
        (NSURLErrorNotConnectedToInternet, DownloadFailure.offline),
        (NSURLErrorNetworkConnectionLost, .offline),
        (NSURLErrorDataNotAllowed, .offline),
        (NSURLErrorCannotWriteToFile, .noSpace),
        (NSURLErrorFileDoesNotExist, .notAvailable),
        (NSURLErrorTimedOut, .other),
        (NSURLErrorBadServerResponse, .other)
    ])
    func mapsURLErrors(code: Int, expected: DownloadFailure) {
        #expect(DownloadFailure(error: NSError(domain: NSURLErrorDomain, code: code)) == expected)
    }

    @Test func findsAFullDiskInUnderlyingErrors() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                            userInfo: [NSUnderlyingErrorKey: posix])
        let url = NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: [NSUnderlyingErrorKey: cocoa])
        #expect(DownloadFailure(error: posix) == .noSpace)
        #expect(DownloadFailure(error: url) == .noSpace)
        #expect(DownloadFailure(error: CocoaError(.fileWriteOutOfSpace)) == .noSpace)
        // The same numbers in another domain mean something else.
        #expect(DownloadFailure(error: NSError(domain: "Other", code: Int(ENOSPC))) == .other)
        #expect(DownloadFailure(error: CocoaError(.fileWriteNoPermission)) == .other)
    }

    @Test(arguments: [
        (200, nil), (206, nil), (404, .notAvailable), (410, .notAvailable), (403, .notAvailable),
        (408, .other), (429, .other), (500, .other), (503, .other), (304, .other)
    ] as [(Int, DownloadFailure?)])
    func mapsHTTPStatuses(status: Int, expected: DownloadFailure?) {
        #expect(DownloadFailure(httpStatus: status) == expected)
    }

    // MARK: - Downloads

    private struct SUT {
        let downloads: Downloads
        let store: FakeDownloadRecords
        let file: URL
        let episode: Episode
        let url: URL
    }

    private func makeSUT(_ makeRecord: (UUID, String) -> Download? = { _, _ in nil }) throws -> SUT {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadFailureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = try #require(URL(string: "https://example.com/\(UUID().uuidString).mp3"))
        let episode = Episode(title: "E", audioURL: url)
        let path = "Downloads/\(episode.id.uuidString).mp3"
        let store = FakeDownloadRecords([makeRecord(episode.id, path)].compactMap { $0 })
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadStubURLProtocol.self]
        return SUT(
            downloads: Downloads(store: store, baseDirectory: base, sessionConfiguration: configuration),
            store: store, file: base.appendingPathComponent(path), episode: episode, url: url
        )
    }

    private func wait(_ sut: SUT, for state: DownloadState) async throws {
        let deadline = Date().addingTimeInterval(5)
        while sut.downloads.states[sut.episode.id] != state, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        await sut.downloads.pendingWritesFinished()
        #expect(sut.downloads.states[sut.episode.id] == state)
    }

    @Test func anErrorPageIsAFailureAndNotAFileAndARetryClearsTheReason() async throws {
        let sut = try makeSUT()
        let id = sut.episode.id
        DownloadStubURLProtocol.stub(url: sut.url, status: 404, data: Data("<html>Not found</html>".utf8))
        defer { DownloadStubURLProtocol.removeStub(url: sut.url) }

        sut.downloads.download(sut.episode)
        try await wait(sut, for: .failed)

        #expect(sut.downloads.failure(for: id) == .notAvailable)
        #expect(await sut.store.record(for: id)?.failure == .notAvailable)
        #expect(!FileManager.default.fileExists(atPath: sut.file.path))

        DownloadStubURLProtocol.stub(url: sut.url, data: Data([1, 2, 3]))
        sut.downloads.download(sut.episode)
        #expect(sut.downloads.states[id] == .downloading)
        #expect(sut.downloads.failure(for: id) == nil)

        try await wait(sut, for: .done)
        #expect(sut.downloads.failure(for: id) == nil)
        #expect(await sut.store.record(for: id)?.failure == nil)
        #expect(FileManager.default.fileExists(atPath: sut.file.path))
    }

    @Test func aLostConnectionIsRecordedAsOffline() async throws {
        let sut = try makeSUT()
        DownloadStubURLProtocol.stub(url: sut.url, error: URLError(.notConnectedToInternet))
        defer { DownloadStubURLProtocol.removeStub(url: sut.url) }

        sut.downloads.download(sut.episode)
        try await wait(sut, for: .failed)

        #expect(await sut.store.record(for: sut.episode.id)?.failure == .offline)
    }

    // MARK: - Results from while the app was closed

    @Test func aFailureDeliveredBeforeTheLaunchReconcileKeepsItsReason() async throws {
        let sut = try makeSUT { Download(episodeID: $0, relativePath: $1, state: .downloading) }

        await sut.downloads.handleFailed(sut.episode.id, .noSpace)
        await sut.downloads.pendingWritesFinished()

        #expect(sut.downloads.states[sut.episode.id] == .failed)
        #expect(await sut.store.record(for: sut.episode.id)?.failure == .noSpace)
    }

    @Test func aKnownReasonIsNotReplacedByALateFailure() async throws {
        let sut = try makeSUT { Download(episodeID: $0, relativePath: $1, state: .failed, failure: .noSpace) }

        await sut.downloads.handleFailed(sut.episode.id, .other)

        #expect(sut.downloads.failure(for: sut.episode.id) == .noSpace)
    }

    @Test func aDownloadFinishedBeforeTheLaunchReconcileIsDone() async throws {
        let sut = try makeSUT { Download(episodeID: $0, relativePath: $1, state: .downloading) }
        try Data([1]).write(to: sut.file)

        await sut.downloads.handleFinished(.init(
            episodeID: sut.episode.id, relativePath: "Downloads/\(sut.file.lastPathComponent)", byteCount: 1
        ))
        await sut.downloads.pendingWritesFinished()

        #expect(sut.downloads.states[sut.episode.id] == .done)
        #expect(await sut.store.record(for: sut.episode.id)?.state == .done)
    }

    @Test func aFailureOfACancelledDownloadIsIgnored() async throws {
        let sut = try makeSUT()
        sut.downloads.download(sut.episode)
        sut.downloads.cancel(sut.episode.id)

        await sut.downloads.handleFailed(sut.episode.id, .offline)
        await sut.downloads.pendingWritesFinished()

        #expect(sut.downloads.states[sut.episode.id] == nil)
        #expect(await sut.store.record(for: sut.episode.id) == nil)
    }
}
