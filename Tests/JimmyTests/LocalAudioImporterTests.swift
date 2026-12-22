import XCTest
@testable import JimmyKit
@testable import Jimmy

/// `LocalAudioImporter` — the file-copy and store-insert path for audio shared to or opened by
/// the app (replaces `BulletproofAudioImporter`/`SharedAudioImporter`), including the relative
/// `audioURL` playback needs to resolve it later (see `AppModel.resolveAudioURL`), and the fix for
/// #86 (imported local-file episodes not showing up in their show's episode list).
@MainActor
final class LocalAudioImporterTests: XCTestCase {
    private func makeTempDatabasePath() -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalAudioImporterTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jimmy.db").path
    }

    /// A source file outside the app container, the way a share-sheet or "Open In" URL arrives.
    private func makeSourceAudioFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalAudioImporterTests-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Recording.m4a")
        try Data("fake audio bytes".utf8).write(to: url)
        return url
    }

    override func tearDown() {
        AppModel.current = nil
        super.tearDown()
    }

    func testImportFileCreatesAnEpisodeOfTheImportedAudioShowWithARelativeAudioURL() async throws {
        let model = AppModel(databasePath: makeTempDatabasePath())
        AppModel.current = model
        let sourceURL = try makeSourceAudioFile()
        let title = "Imported Recording \(UUID().uuidString)"

        let importedEpisode = await LocalAudioImporter.shared.importFile(from: sourceURL, title: title)
        let episode = try XCTUnwrap(importedEpisode)
        defer { try? FileManager.default.removeItem(at: resolvedAudioURL(for: episode)) }

        XCTAssertEqual(episode.title, title)
        XCTAssertEqual(episode.podcastID, LocalAudioImporter.importedAudioPodcastID)
        // No scheme: a path relative to the app container, not an absolute remote URL.
        XCTAssertNil(episode.audioURL?.scheme)

        let stored = try await model.readyStore?.episodes(podcastID: LocalAudioImporter.importedAudioPodcastID)
        XCTAssertEqual(stored?.map(\.title), [title])

        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedAudioURL(for: episode).path))
    }

    func testSecondImportLandsOnTheSameShowAsTheFirst() async throws {
        let model = AppModel(databasePath: makeTempDatabasePath())
        AppModel.current = model
        let firstTitle = "First \(UUID().uuidString)"
        let secondTitle = "Second \(UUID().uuidString)"

        let firstSourceURL = try makeSourceAudioFile()
        let importedFirst = await LocalAudioImporter.shared.importFile(from: firstSourceURL, title: firstTitle)
        let first = try XCTUnwrap(importedFirst)
        let secondSourceURL = try makeSourceAudioFile()
        let importedSecond = await LocalAudioImporter.shared.importFile(from: secondSourceURL, title: secondTitle)
        let second = try XCTUnwrap(importedSecond)
        defer {
            try? FileManager.default.removeItem(at: resolvedAudioURL(for: first))
            try? FileManager.default.removeItem(at: resolvedAudioURL(for: second))
        }

        XCTAssertEqual(first.podcastID, second.podcastID)
        let podcasts = try await model.readyStore?.podcasts()
        XCTAssertEqual(podcasts?.filter { $0.id == LocalAudioImporter.importedAudioPodcastID }.count, 1)
    }

    func testUnsupportedSharedFileShowsActionableFeedback() async {
        let importer = LocalAudioImporter()
        let invalid = URL(fileURLWithPath: "/tmp/NotAudio.xyz")
        await importer.handleSharedFile(from: invalid)
        XCTAssertNil(importer.pendingURL)
        XCTAssertTrue(importer.sharedFileFailure?.localizedDescription.contains("M4A or MP3") == true)
    }

    func testOpusOnlyEntersNamingFlowWhenItsDecodeProbeSucceeds() async {
        let file = URL(fileURLWithPath: "/tmp/Sample.OPUS")
        let supported = LocalAudioImporter(canDecodeOpus: { $0 == file })
        let unsupported = LocalAudioImporter(canDecodeOpus: { _ in false })
        await supported.handleSharedFile(from: file)
        XCTAssertEqual(supported.pendingURL, file)
        XCTAssertNil(supported.sharedFileFailure)
        await unsupported.handleSharedFile(from: file)
        XCTAssertNil(unsupported.pendingURL)
        XCTAssertTrue(unsupported.sharedFileFailure?.localizedDescription.contains("Opus") == true)
    }

    func testRealOggOpusIsEitherDecodedAndStoredOrClearlyRejected() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "whatsapp-layout-tone", withExtension: "opus"))
        let importer = LocalAudioImporter()
        await importer.handleSharedFile(from: file)
        if importer.pendingURL == nil {
            print("JIMMY_OPUS_FIXTURE_OUTCOME unsupported-with-conversion-guidance")
            XCTAssertTrue(importer.sharedFileFailure?.localizedDescription.contains("M4A or MP3") == true)
            return
        }
        XCTAssertEqual(importer.pendingURL, file)
        XCTAssertNil(importer.sharedFileFailure)
        let model = AppModel(databasePath: makeTempDatabasePath())
        AppModel.current = model
        let imported = await importer.importFile(from: file, title: "Opus fixture \(UUID().uuidString)")
        let episode = try XCTUnwrap(imported)
        let copied = resolvedAudioURL(for: episode)
        defer { try? FileManager.default.removeItem(at: copied) }
        XCTAssertEqual(copied.pathExtension.lowercased(), "opus")
        XCTAssertEqual(try Data(contentsOf: copied), try Data(contentsOf: file))
        print("JIMMY_OPUS_FIXTURE_OUTCOME native-decoded-and-stored")
    }

    private func resolvedAudioURL(for episode: JimmyKit.Episode) -> URL {
        let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsDirectory.appendingPathComponent(episode.audioURL?.path ?? "")
    }
}
