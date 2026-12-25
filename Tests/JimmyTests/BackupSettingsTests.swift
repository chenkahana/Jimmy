import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Restoring a backup sets only the preferences a backup carries, each with its own type (#237).
@MainActor
final class BackupSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults()

    override func setUp() async throws {
        suiteName = "BackupSettingsTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        AppModel.current = nil
    }

    func testUnknownKeysAreIgnored() {
        BackupSettings.restore(
            ["privateHPRPreview.ttsOptIn": "true", "iCloudSyncEnabled": "1", "lastPlayingEpisodeID": "x", "voiceClarity": "1"],
            to: defaults
        )

        XCTAssertEqual(Set(defaults.persistentDomain(forName: suiteName)?.keys.map(\.self) ?? []), ["voiceClarity"])
    }

    func testFlagsComeBackAsBooleans() {
        BackupSettings.restore(
            ["voiceClarity": "1", "skipSilence": "0", "highContrastMode": "true", "autoRestoreLastEpisode": "false"],
            to: defaults
        )

        for (key, expected) in ["voiceClarity": true, "skipSilence": false, "highContrastMode": true, "autoRestoreLastEpisode": false] {
            XCTAssertEqual(defaults.object(forKey: key).map(isBoolean), true, "\(key) isn't stored as a Bool")
            XCTAssertEqual(defaults.bool(forKey: key), expected, key)
        }
    }

    func testValuesOfTheWrongTypeKeepTheCurrentSetting() {
        let current: [String: String] = [
            "playbackSpeed": "1.5", "skipForwardDuration": "30", "skipBackwardDuration": "10", "voiceClarity": "0",
            "volumeBoost": "high", "appearanceMode": "dark"
        ]
        BackupSettings.restore(current, to: defaults)
        let before = BackupSettings.export(from: defaults)

        for wrong in ["nan", "inf", "-1", "0.1", "1e9", "banana", ""] {
            BackupSettings.restore(current.mapValues { _ in wrong }, to: defaults)
            XCTAssertEqual(BackupSettings.export(from: defaults), before, "\"\(wrong)\" changed a setting")
        }
    }

    func testExportThenRestoreBringsEverySettingBack() throws {
        let values: [String: Any] = [
            "playbackSpeed": 1.25, "skipForwardDuration": 45.0, "skipBackwardDuration": 10.0, "appearanceMode": "light",
            "episodeSwipeAction": "addToQueue", "queueSwipeAction": "markAsPlayed", "autoRestoreLastEpisode": false,
            "highContrastMode": true, "volumeBoost": "normal", "voiceClarity": true, "skipSilence": true
        ]
        for (key, value) in values { defaults.set(value, forKey: key) }
        let exported = BackupSettings.export(from: defaults)
        XCTAssertEqual(Set(exported.keys), Set(values.keys))

        defaults.removePersistentDomain(forName: suiteName)
        BackupSettings.restore(exported, to: defaults)

        let restored = try XCTUnwrap(defaults.persistentDomain(forName: suiteName))
        XCTAssertEqual(restored as NSDictionary, values as NSDictionary)
    }

    /// The whole file, written the way every version so far has written it.
    func testABackupFromAnEarlierVersionRestores() async throws {
        let standard = UserDefaults.standard
        let keys = ["voiceClarity", "playbackSpeed", "jimmy.test.unknown"]
        let saved = keys.map { ($0, standard.object(forKey: $0)) }
        defer { for (key, value) in saved { standard.set(value, forKey: key) } }
        keys.forEach(standard.removeObject)

        let model = AppModel(databasePath: AppModel.temporaryDatabasePath())
        AppModel.current = model
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("""
            {"bookmarks": [], "createdAt": "2026-12-01T10:00:00Z", "episodes": [], "podcasts": [], "progress": [],
             "settings": {"voiceClarity": "1", "playbackSpeed": "1.5", "jimmy.test.unknown": "1"}, "version": 2}
            """.utf8).write(to: file)

        let counts = try await BackupService.shared.importBackup(from: file)
        withExtendedLifetime(model) {}

        XCTAssertEqual(counts.podcasts, 0)
        XCTAssertTrue(standard.bool(forKey: "voiceClarity"))
        XCTAssertEqual(standard.double(forKey: "playbackSpeed"), 1.5)
        XCTAssertNil(standard.object(forKey: "jimmy.test.unknown"))
    }

    private func isBoolean(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }
}
