import Foundation
import SwiftUI
import os

nonisolated struct JimmyCustomTheme: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var scheme: JimmyThemeScheme
    var palette: JimmyThemePalette

    var isValid: Bool {
        name == name.trimmingCharacters(in: .whitespacesAndNewlines) && (1...40).contains(name.count)
            && palette.hasAllRoles && JimmyThemeValidation.isReadable(palette, scheme: scheme)
    }
}

nonisolated enum JimmyThemeChoice: Equatable, Sendable {
    case system, nativeLight, nativeDark, preset(String), custom(UUID)

    var key: String {
        switch self {
        case .system: "system"
        case .nativeLight: "native/light"
        case .nativeDark: "native/dark"
        case .preset(let id): "preset/\(id)"
        case .custom(let id): "custom/\(id.uuidString)"
        }
    }

    init?(key: String) {
        switch key {
        case "system": self = .system
        case "native/light": self = .nativeLight
        case "native/dark": self = .nativeDark
        default:
            if key.hasPrefix("preset/"), key.count > 7 { self = .preset(String(key.dropFirst(7))) }
            else if key.hasPrefix("custom/"), let id = UUID(uuidString: String(key.dropFirst(7))) { self = .custom(id) }
            else { return nil }
        }
    }

    var legacyKey: String {
        switch self {
        case .nativeLight: "light"
        case .nativeDark: "dark"
        default: "system"
        }
    }

    static func legacy(in defaults: UserDefaults) -> Self {
        // An unrecognized new value never falls back to older conflicting keys.
        if let raw = defaults.string(forKey: "appearanceMode") {
            switch raw {
            case "light": return .nativeLight
            case "dark": return .nativeDark
            default: return .system
            }
        }
        guard defaults.object(forKey: "followSystemAppearance") as? Bool == false else { return .system }
        return defaults.bool(forKey: "darkMode") ? .nativeDark : .nativeLight
    }
}

nonisolated struct JimmyThemeAppearance: Equatable, Sendable {
    var name: String
    var scheme: JimmyThemeScheme?
    var palette: JimmyThemePalette?

    static let system = Self(name: String(localized: "System"), scheme: nil, palette: nil)
}

extension JimmyThemeAppearance {
    var colorScheme: ColorScheme? {
        switch scheme {
        case .light: .light
        case .dark: .dark
        case nil: nil
        }
    }
}

/// Keep the on-device choice and saved profiles apart from an ephemeral preview. Cancel never writes defaults.
@MainActor @Observable final class JimmyThemeStore {
    static let storageKey = "jimmy.theme.preferences.v1"
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "Themes")
    private let defaults: UserDefaults
    private let storageURL: URL?
    private let preservesLegacyAppearance: Bool
    let presets: [JimmyStockTheme]
    private(set) var custom: [JimmyCustomTheme] = []
    private(set) var committed: JimmyThemeChoice = .system
    private(set) var preview: JimmyThemeAppearance?

    private struct Saved: Codable {
        let schema: Int
        let selection: String
        let custom: [JimmyCustomTheme]
    }

    convenience init() {
        let manager = FileManager.default
        #if DEBUG
        if (ThemePreviewFixture.isRequested || ThemePreviewFixture.isQueuePaintProof), let id = ThemePreviewFixture.persistenceID {
            let file = manager.temporaryDirectory.appendingPathComponent("JimmyThemeUITest-\(id.uuidString).json")
            let wantsSynthetic = ProcessInfo.processInfo.environment["JIMMY_THEME_CORRECTNESS_FIXTURE"] != nil
            let catalog = wantsSynthetic ? ThemePreviewFixture.testCatalog() : JimmyThemeCatalog.load()
            self.init(catalog: catalog, defaults: .standard, storageURL: file, allowLegacy: false)
            return
        }
        #endif
        let file = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Appearance", isDirectory: true)
            .appendingPathComponent("theme-v1.json")
        self.init(catalog: JimmyThemeCatalog.load(), defaults: .standard, storageURL: file)
    }

    init(catalog: JimmyThemeCatalog?, defaults: UserDefaults, storageURL: URL?, allowLegacy: Bool = true) {
        self.defaults = defaults
        self.storageURL = storageURL
        preservesLegacyAppearance = allowLegacy
        presets = catalog?.presets ?? []
        if catalog == nil { Self.logger.error("Bundled theme catalog unavailable; using native appearance") }
        let fileExists = storageURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let reviewDefaults = allowLegacy ? defaults.data(forKey: Self.storageKey) : nil
        if fileExists || reviewDefaults != nil {
            // Preserve unrecognized/corrupt data until the listener explicitly changes the theme.
            let stored = fileExists ? storageURL.flatMap { try? Data(contentsOf: $0) } : reviewDefaults
            if let stored, let saved = try? JSONDecoder().decode(Saved.self, from: stored), saved.schema == 1 {
                var ids = Set<UUID>()
                custom = saved.custom.filter { $0.isValid && ids.insert($0.id).inserted }
                if let selected = JimmyThemeChoice(key: saved.selection), appearance(for: selected) != nil {
                    committed = selected
                }
            }
        } else if allowLegacy {
            committed = JimmyThemeChoice.legacy(in: defaults)
        }
    }

    var active: JimmyThemeAppearance { preview ?? (appearance(for: committed) ?? .system) }
    var selectedName: String { appearance(for: committed)?.name ?? JimmyThemeAppearance.system.name }

    func appearance(for choice: JimmyThemeChoice) -> JimmyThemeAppearance? {
        switch choice {
        case .system: .system
        case .nativeLight: .init(name: String(localized: "Light"), scheme: .light, palette: nil)
        case .nativeDark: .init(name: String(localized: "Dark"), scheme: .dark, palette: nil)
        case .preset(let id): presets.first { $0.id == id }.map { .init(name: $0.name, scheme: $0.scheme, palette: $0.palette) }
        case .custom(let id): custom.first { $0.id == id }.map { .init(name: $0.name, scheme: $0.scheme, palette: $0.palette) }
        }
    }

    func showPreview(_ choice: JimmyThemeChoice) { preview = appearance(for: choice) }
    func showPreview(_ appearance: JimmyThemeAppearance) { preview = appearance }
    func clearPreview() { preview = nil }

    @discardableResult func apply(_ choice: JimmyThemeChoice) -> Bool {
        guard appearance(for: choice) != nil, save(choice, profiles: custom) else { return false }
        committed = choice
        clearPreview()
        return true
    }

    @discardableResult func saveProfile(_ profile: JimmyCustomTheme) -> Bool {
        guard profile.isValid else { return false }
        var profiles = custom
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        guard save(committed, profiles: profiles) else { return false }
        custom = profiles
        return true
    }

    @discardableResult func delete(_ id: UUID) -> Bool {
        let profiles = custom.filter { $0.id != id }
        let next = committed == .custom(id) ? .system : committed
        guard save(next, profiles: profiles) else { return false }
        custom = profiles
        committed = next
        clearPreview()
        return true
    }

    private func save(_ choice: JimmyThemeChoice, profiles: [JimmyCustomTheme]) -> Bool {
        guard let storageURL else { return false }
        do {
            let data = try JSONEncoder().encode(Saved(schema: 1, selection: choice.key, custom: profiles))
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
            // Older backups know a bare appearanceMode value, but custom profiles are never exported.
            if preservesLegacyAppearance { defaults.set(choice.legacyKey, forKey: "appearanceMode") }
            return true
        } catch {
            Self.logger.error("Theme preference write failed")
            return false
        }
    }
}
