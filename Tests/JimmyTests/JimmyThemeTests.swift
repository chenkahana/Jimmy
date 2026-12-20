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

    func testSystemDefaultPreservesLegacyLightDarkAndFallsBackForUnknown() throws {
        let suite = "JimmyThemeTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults).committed, .system)
        XCTAssertNil(JimmyThemeStore(catalog: catalog, defaults: defaults).active.scheme)

        defaults.set(false, forKey: "followSystemAppearance")
        defaults.set(true, forKey: "darkMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults).committed, .nativeDark)
        defaults.set("light", forKey: "appearanceMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults).committed, .nativeLight)
        defaults.set("unrecognized-choice", forKey: "appearanceMode")
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults).committed, .system)

        let future = Data(#"{"schema":7,"selection":"preset/future","custom":[]}"#.utf8)
        defaults.set(future, forKey: JimmyThemeStore.storageKey)
        XCTAssertEqual(JimmyThemeStore(catalog: catalog, defaults: defaults).committed, .system)
        XCTAssertEqual(defaults.data(forKey: JimmyThemeStore.storageKey), future)
    }

    func testCustomDraftAndSavedSelectionSurviveOnlyWhenCommitted() throws {
        let suite = "JimmyThemeTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = try XCTUnwrap(JimmyThemeCatalog.load())
        let stock = try XCTUnwrap(catalog.presets.first { $0.id == "nightshade" })
        var draft = stock.palette.normal
        draft["accent"] = "#D6BBFF"
        let safe = try JimmyThemeValidation.build(from: draft, scheme: stock.scheme).get()
        XCTAssertEqual(safe.rgb(.accent)?.string, "#D6BBFF")
        let profile = JimmyCustomTheme(id: UUID(), name: "Preview Test", scheme: stock.scheme, palette: safe)
        let store = JimmyThemeStore(catalog: catalog, defaults: defaults)
        store.showPreview(.init(name: profile.name, scheme: profile.scheme, palette: profile.palette))
        XCTAssertEqual(store.active.name, profile.name)
        XCTAssertNil(defaults.data(forKey: JimmyThemeStore.storageKey))
        store.clearPreview()
        XCTAssertEqual(store.active, .system)
        XCTAssertTrue(store.saveProfile(profile))
        XCTAssertEqual(store.committed, .system)
        XCTAssertTrue(store.apply(.custom(profile.id)))
        let relaunched = JimmyThemeStore(catalog: catalog, defaults: defaults)
        XCTAssertEqual(relaunched.active.palette, safe)
        XCTAssertEqual(relaunched.active.name, profile.name)
        XCTAssertTrue(relaunched.delete(profile.id))
        XCTAssertEqual(relaunched.active, .system)
        draft["accent"] = draft["surface"]
        XCTAssertThrowsError(try JimmyThemeValidation.build(from: draft, scheme: stock.scheme).get())
    }
}
