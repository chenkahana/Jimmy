import XCTest
import UIKit

final class ThemePickerTests: XCTestCase {
    @MainActor
    func testPresetsAndCustomThemeOnNativeScreens() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "suite-theme-correctness", withExtension: "json"))
        let app = launch(syntheticCatalog: try Data(contentsOf: url))
        openTheme(in: app)
        let themedForm = app.collectionViews.firstMatch
        XCTAssertTrue(app.buttons["theme.system"].isSelected, "A fresh install defaults to System")
        capture("01-System-theme-picker", app)

        let dracula = app.buttons["theme.nightshade"]
        reveal(dracula, in: themedForm, app: app)
        dracula.tap()
        XCTAssertTrue(dracula.isSelected)
        try assertCanvas(0x171C24, in: capture("02-Synthetic-dark-picker", app))
        app.buttons["theme.apply"].tap()
        closeTheme(in: app)
        try assertCanvas(0x171C24, in: capture("03-Synthetic-dark-Library", app))

        openTheme(in: app)
        let linen = app.buttons["theme.linen"]
        reveal(linen, in: themedForm, app: app)
        linen.tap()
        try assertCanvas(0xF4F0E9, in: capture("04-Synthetic-light-preview", app))
        app.buttons["theme.cancel"].tap()
        closeTheme(in: app)
        try assertCanvas(0x171C24, in: app.screenshot())

        openTheme(in: app)
        reveal(dracula, in: themedForm, app: app)
        XCTAssertTrue(dracula.isSelected)
        for id in ["noir", "bright", "nightshade", "neon", "linen", "tide"] {
            reveal(app.buttons["theme.\(id)"], in: themedForm, app: app)
        }
        let create = app.buttons["theme.create"]
        reveal(create, in: themedForm, app: app)
        create.tap()
        let name = app.textFields["theme.editor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        name.tap()
        name.typeText("Plum Paper\n")
        let hex = app.textFields["theme.editor.accent"]
        reveal(hex, in: app.collectionViews.firstMatch, app: app)
        replace(hex, with: "#171C24")
        XCTAssertFalse(app.buttons["theme.editor.save"].isEnabled, "Unreadable Accent must not be saved")
        replace(hex, with: "#D6BBFF")
        let preview = app.buttons["theme.editor.preview"]
        reveal(preview, in: app.collectionViews.firstMatch, app: app)
        preview.tap()
        try assertCanvas(0x171C24, in: capture("05-Custom-editor-preview", app))
        app.buttons["theme.editor.save"].tap()

        let option = app.buttons["theme.custom-options"]
        reveal(option, in: themedForm, app: app)
        option.tap()
        app.buttons["Edit Theme"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        replace(name, with: "Violet Signal")
        app.buttons["theme.editor.save"].tap()
        XCTAssertTrue(app.buttons["theme.apply"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["theme.apply"].tap()
        closeTheme(in: app)

        app.terminate()
        app.launch()
        waitForLibrary(in: app)
        try assertCanvas(0x171C24, in: app.screenshot())
        openTheme(in: app)
        let custom = app.buttons.matching(NSPredicate(format: "label == %@", "Violet Signal")).firstMatch
        reveal(custom, in: themedForm, app: app)
        XCTAssertTrue(custom.isSelected)
        capture("06-Custom-theme-persisted", app)

        // Reopen and cancel an edit without changing the saved name or turning off the custom theme.
        option.tap()
        app.buttons["Edit Theme"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replace(name, with: "Unsaved Edit")
        app.buttons["theme.editor.cancel"].tap()
        reveal(custom, in: themedForm, app: app)
        XCTAssertTrue(custom.isSelected)
        XCTAssertFalse(app.buttons["Unsaved Edit"].exists)

        option.tap()
        app.buttons["Delete Theme"].tap()
        let confirm = app.buttons["Delete Theme"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        XCTAssertFalse(custom.exists)
        // Deleting the active profile is a committed return to System, not an ephemeral preview.
        app.buttons["theme.cancel"].tap()
        closeTheme(in: app)
        app.terminate()
        app.launch()
        waitForLibrary(in: app)
        openTheme(in: app)
        XCTAssertTrue(app.buttons["theme.system"].isSelected)
        XCTAssertFalse(custom.exists)
    }

    @MainActor
    func testActualBundledStockListRenders() throws {
        struct Catalog: Decodable {
            struct Preset: Decodable { let id: String }
            let presets: [Preset]
        }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog.generated", withExtension: "json"))
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(catalog.presets.count, 6)
        let app = launch()
        openTheme(in: app)
        XCTAssertTrue(app.buttons["theme.system"].isSelected)
        for preset in catalog.presets {
            reveal(app.buttons["theme.\(preset.id)"], in: app.collectionViews.firstMatch, app: app)
        }
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in list: XCUIElement, app: XCUIApplication) {
        let scroll = list.exists ? list : app
        for _ in 0..<4 where !element.isHittable { scroll.swipeUp() }
        for _ in 0..<4 where !element.isHittable { scroll.swipeDown() }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    @MainActor
    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text + "\n")
    }

    @MainActor
    private func launch(arguments: [String] = [], syntheticCatalog: Data? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demoLibrary", "-AppleLanguages", "(en)"] + arguments
        app.launchEnvironment = [
            "JIMMY_DEMO_DB_ID": "theme-preview-\(UUID())",
            "JIMMY_DEMO_FIXTURE": "theme-preview",
            "JIMMY_DEMO_THEME_PERSISTENCE_ID": UUID().uuidString,
            "JIMMY_SCREENSHOT_ROUTE": "jimmy://library"
        ]
        if let syntheticCatalog {
            app.launchEnvironment["JIMMY_THEME_CORRECTNESS_FIXTURE"] = syntheticCatalog.base64EncodedString()
        }
        app.launch()
        waitForLibrary(in: app)
        return app
    }

    @MainActor
    private func waitForLibrary(in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 15), app.debugDescription)
        let fixtureShow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Field Notes")).firstMatch
        XCTAssertTrue(fixtureShow.waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor
    private func openTheme(in app: XCUIApplication) {
        app.buttons["shell.more"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        settings.tap()
        let theme = app.buttons["settings.theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 5), app.debugDescription)
        theme.tap()
        XCTAssertTrue(app.buttons["theme.apply"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    private func closeTheme(in app: XCUIApplication) {
        let done = app.navigationBars["Settings"].buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        waitForLibrary(in: app)
    }

    @MainActor @discardableResult
    private func capture(_ name: String, _ app: XCUIApplication) -> XCUIScreenshot {
        let image = app.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }

    @MainActor
    private func assertCanvas(_ color: UInt32, in screenshot: XCUIScreenshot) throws {
        // Sample pixels from the screenshot, not an accessibility flag or a test-only theme label.
        let image = try XCTUnwrap(UIImage(data: screenshot.pngRepresentation)?.cgImage)
        let side = 100
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: side, height: side,
              bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let red = Int((color >> 16) & 255), green = Int((color >> 8) & 255), blue = Int(color & 255)
        let matches = stride(from: 0, to: pixels.count, by: 4).filter { offset in
            abs(Int(pixels[offset]) - red) <= 4 && abs(Int(pixels[offset + 1]) - green) <= 4
                && abs(Int(pixels[offset + 2]) - blue) <= 4
        }
        XCTAssertGreaterThan(matches.count, 200, "The live screen must render a visible area of the selected canvas")
    }
}
