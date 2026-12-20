import Foundation
import XCTest
@testable import Jimmy

@MainActor
final class JimmyThemeTests: XCTestCase {
    func testBundledCatalogMatchesPinnedSuiteDataAndContrast() throws {
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        XCTAssertEqual(catalog.catalogVersion, "0.1.0-proposal.3")
        XCTAssertEqual(catalog.sourceSHA256, JimmyThemeCatalog.sourceDigest)
        XCTAssertEqual(catalog.presets.map(\.id), ["noir", "bright", "nightshade", "neon", "linen", "tide"])
        let inspired = try XCTUnwrap(catalog.presets.first { $0.id == "nightshade" })
        XCTAssertEqual(inspired.name, "Darcula (IntelliJ)")
        XCTAssertEqual(inspired.palette.rgb(.accent)?.string, "#FFC66D")
        XCTAssertEqual(inspired.palette.rgb(.accentFill)?.string, "#CC7832")
        for preset in catalog.presets {
            XCTAssertTrue(JimmyThemeValidation.isReadable(preset.palette, scheme: preset.scheme), preset.id)
        }
    }

    func testGeneratedResourceRejectsEvenAOneByteLocalEdit() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "catalog.generated", withExtension: "json"))
        var edited = try Data(contentsOf: url)
        XCTAssertNotNil(JimmyThemeCatalog.decodeGeneratedResource(edited))
        edited.append(10) // Still valid JSON; not the exact generated Design artifact.
        XCTAssertNil(JimmyThemeCatalog.decodeGeneratedResource(edited))
    }

    func testSystemDefaultPreservesLegacyLightDarkAndFallsBackForUnknown() throws {
        let suite = "JimmyThemeTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)/theme.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).committed, .system)
        XCTAssertNil(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).active.scheme)

        defaults.set(false, forKey: "followSystemAppearance")
        defaults.set(true, forKey: "darkMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).committed, .nativeDark)
        defaults.set("light", forKey: "appearanceMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).committed, .nativeLight)
        defaults.set("unrecognized-choice", forKey: "appearanceMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).committed, .system)

        let future = Data(#"{"schema":7,"selection":"preset/future","custom":[]}"#.utf8)
        defaults.set(future, forKey: JimmyThemeStore.storageKey)
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file).committed, .system)
        XCTAssertEqual(defaults.data(forKey: JimmyThemeStore.storageKey), future)
    }

    func testCustomDraftAndSavedSelectionSurviveOnlyWhenCommitted() throws {
        let suite = "JimmyThemeTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)/theme.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        let stock = try XCTUnwrap(catalog.presets.first { $0.id == "nightshade" })
        var draft = stock.palette.normal
        draft["accent"] = "#D6BBFF"
        let safe = try JimmyThemeValidation.build(from: draft, scheme: stock.scheme).get()
        XCTAssertEqual(safe.rgb(.accent)?.string, "#D6BBFF")
        let profile = JimmyCustomTheme(id: UUID(), name: "Preview Test", scheme: stock.scheme, palette: safe)
        let store = JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file)
        store.showPreview(.init(name: profile.name, scheme: profile.scheme, palette: profile.palette))
        XCTAssertEqual(store.active.name, profile.name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        store.clearPreview()
        XCTAssertEqual(store.active, .system)
        XCTAssertTrue(store.saveProfile(profile))
        XCTAssertEqual(store.committed, .system)
        XCTAssertTrue(store.apply(.custom(profile.id)))
        let relaunched = JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(relaunched.active.palette, safe)
        XCTAssertEqual(relaunched.active.name, profile.name)
        XCTAssertTrue(relaunched.delete(profile.id))
        XCTAssertEqual(relaunched.active, .system)
        let impossible = file.appendingPathComponent("not-a-directory.json")
        let writeFailure = JimmyThemeStore(catalog: catalog, defaults: defaults, storageURL: impossible)
        XCTAssertFalse(writeFailure.apply(.preset("nightshade")))
        XCTAssertEqual(writeFailure.committed, .system)
        XCTAssertEqual(relaunched.active, .system)
        draft["accent"] = draft["surface"]
        XCTAssertThrowsError(try JimmyThemeValidation.build(from: draft, scheme: stock.scheme).get())
    }
}
