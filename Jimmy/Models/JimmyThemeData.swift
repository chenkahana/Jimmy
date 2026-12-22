import CryptoKit
import Foundation
import SwiftUI

nonisolated enum JimmyThemeScheme: String, CaseIterable, Codable, Sendable {
    case light, dark
}

nonisolated enum JimmyThemeRole: String, CaseIterable, Sendable {
    case background, surface, main, text, muted, accent, accentFill, onAccent, outline

    static let bases: [Self] = [.background, .surface, .main]
    static let inks: [Self] = [.text, .muted, .accent, .accentFill, .onAccent, .outline]
}

nonisolated struct JimmyThemeRGB: Equatable, Sendable {
    let hex: UInt32

    init(_ hex: UInt32) { self.hex = hex }

    init?(_ text: String) {
        guard text.utf8.count == 7, text.first == "#",
              text.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }),
              let hex = UInt32(text.dropFirst(), radix: 16) else { return nil }
        self.hex = hex
    }

    var string: String { String(format: "#%06X", hex) }
    var red: Double { Double((hex >> 16) & 255) / 255 }
    var green: Double { Double((hex >> 8) & 255) / 255 }
    var blue: Double { Double(hex & 255) / 255 }

    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(_ other: Self) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func blended(toward other: Self, amount: Double) -> Self {
        func mix(_ a: Double, _ b: Double) -> UInt32 { UInt32(((a + amount * (b - a)) * 255).rounded()) }
        return Self(mix(red, other.red) << 16 | mix(green, other.green) << 8 | mix(blue, other.blue))
    }

    static let black = Self(0)
    static let white = Self(0xFFFFFF)
}

nonisolated struct JimmyThemePalette: Codable, Equatable, Sendable {
    var normal: [String: String]
    var increased: [String: String]

    func rgb(_ role: JimmyThemeRole, increased: Bool = false) -> JimmyThemeRGB? {
        let hex = (increased ? self.increased[role.rawValue] : nil) ?? normal[role.rawValue]
        return hex.flatMap(JimmyThemeRGB.init)
    }

    /// Runtime loading verifies the structure in addition to the canonical generation checks.
    var hasAllRoles: Bool {
        Set(normal.keys) == Set(JimmyThemeRole.allCases.map(\.rawValue))
            && Set(increased.keys) == Set(JimmyThemeRole.inks.map(\.rawValue))
            && normal.values.allSatisfy { JimmyThemeRGB($0) != nil }
            && increased.values.allSatisfy { JimmyThemeRGB($0) != nil }
    }
}

extension JimmyThemeRGB {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

extension JimmyThemePalette {
    func color(_ role: JimmyThemeRole, increased: Bool = false) -> Color {
        rgb(role, increased: increased)?.color ?? .primary
    }

    var canvasColor: Color { color(.background) }
    var surfaceColor: Color { color(.surface) }
}

nonisolated struct JimmyStockTheme: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let note: String
    let scheme: JimmyThemeScheme
    let palette: JimmyThemePalette

    private enum CodingKeys: String, CodingKey { case id, name, note, scheme, normal, increased }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        note = try container.decode(String.self, forKey: .note)
        scheme = try container.decode(JimmyThemeScheme.self, forKey: .scheme)
        palette = JimmyThemePalette(normal: try container.decode([String: String].self, forKey: .normal),
                                    increased: try container.decode([String: String].self, forKey: .increased))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(note, forKey: .note)
        try container.encode(scheme, forKey: .scheme)
        try container.encode(palette.normal, forKey: .normal)
        try container.encode(palette.increased, forKey: .increased)
    }
}

nonisolated struct JimmyThemeCatalog: Decodable, Sendable {
    struct Receipt: Decodable, Sendable {
        let artifactSHA256: String
        let catalogSourceSHA256: String
    }

    static func receipt(bundle: Bundle = .main) -> Receipt? {
        guard let url = bundle.url(forResource: "catalog.receipt", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }

    let schemaVersion: Int
    let catalogVersion: String
    let colorSpace: String
    let sourceSHA256: String
    let presets: [JimmyStockTheme]

    static func load(bundle: Bundle = .main) -> Self? {
        guard let url = bundle.url(forResource: "catalog.generated", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let receipt = receipt(bundle: bundle) else { return nil }
        return decodeGeneratedResource(bytes, receipt: receipt)
    }

    static func decodeGeneratedResource(_ bytes: Data, receipt: Receipt) -> Self? {
        // Check the complete generated artifact, not a fingerprint that can be left stale inside edited JSON.
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == receipt.artifactSHA256,
              let value = try? JSONDecoder().decode(Self.self, from: bytes),
              value.schemaVersion == 1, value.colorSpace == "sRGB", value.sourceSHA256 == receipt.catalogSourceSHA256,
              value.presets.count >= 6, Set(value.presets.map(\.id)).count == value.presets.count,
              value.presets.allSatisfy({ $0.palette.hasAllRoles && JimmyThemeValidation.isReadable($0.palette, scheme: $0.scheme) })
        else { return nil }
        return value
    }
}

nonisolated enum JimmyThemeValidation {
    /// Stable string keys let each editor localize validation copy without persisting it.
    enum Issue: Equatable, Sendable { case invalidColor, wrongScheme, unreadable(JimmyThemeRole), invalidFilledControl }

    static func issue(_ palette: JimmyThemePalette, scheme: JimmyThemeScheme, increased: Bool = false) -> Issue? {
        let colors = JimmyThemeRole.allCases.compactMap { palette.rgb($0, increased: increased) }
        guard colors.count == JimmyThemeRole.allCases.count else { return .invalidColor }
        let bases = JimmyThemeRole.bases.compactMap { palette.rgb($0) }
        let nativeInk: JimmyThemeRGB = scheme == .dark ? .white : .black
        guard bases.allSatisfy({ nativeInk.contrast($0) >= 7 }) else { return .wrongScheme }
        for role in [JimmyThemeRole.text, .muted, .accent, .outline] {
            guard let ink = palette.rgb(role, increased: increased) else { return .invalidColor }
            let floor = role == .outline ? (increased ? 4.5 : 3) : (increased || role == .text ? 7 : 4.5)
            guard bases.allSatisfy({ ink.contrast($0) >= floor }) else { return .unreadable(role) }
        }
        guard let fill = palette.rgb(.accentFill, increased: increased),
              let ink = palette.rgb(.onAccent, increased: increased), fill.contrast(ink) >= (increased ? 7 : 4.5),
              bases.allSatisfy({ fill.contrast($0) >= 3 }) else { return .invalidFilledControl }
        return nil
    }

    static func isReadable(_ palette: JimmyThemePalette, scheme: JimmyThemeScheme) -> Bool {
        issue(palette, scheme: scheme) == nil && issue(palette, scheme: scheme, increased: true) == nil
    }

    /// Main, accent and any advanced fields in the draft stay exact. Only companion roles are derived.
    static func build(from normal: [String: String], scheme: JimmyThemeScheme) -> Result<JimmyThemePalette, DraftError> {
        var palette = JimmyThemePalette(normal: normal, increased: [:])
        guard let accent = palette.rgb(.accent) else { return .failure(DraftError(issue: .invalidColor)) }
        let bases = JimmyThemeRole.bases.compactMap { palette.rgb($0) }
        guard bases.count == 3 else { return .failure(DraftError(issue: .invalidColor)) }
        let nativeInk: JimmyThemeRGB = scheme == .dark ? .white : .black
        guard bases.allSatisfy({ nativeInk.contrast($0) >= 7 }) else { return .failure(DraftError(issue: .wrongScheme)) }
        guard let outline = nearest(accent, over: bases, minimum: 3),
              let fill = nearest(accent, over: bases, minimum: 3) else {
            return .failure(DraftError(issue: .invalidFilledControl))
        }
        palette.normal[JimmyThemeRole.outline.rawValue] = outline.string
        palette.normal[JimmyThemeRole.accentFill.rawValue] = fill.string
        palette.normal[JimmyThemeRole.onAccent.rawValue] = bestInk(on: fill).string
        if let problem = issue(palette, scheme: scheme) { return .failure(DraftError(issue: problem)) }
        for role in [JimmyThemeRole.text, .muted, .accent, .outline, .accentFill] {
            guard let start = palette.rgb(role), let adjusted = nearest(start, over: bases, minimum: role == .outline ? 4.5 : 7) else {
                return .failure(DraftError(issue: .unreadable(role)))
            }
            palette.increased[role.rawValue] = adjusted.string
        }
        guard let highFill = palette.rgb(.accentFill, increased: true) else {
            return .failure(DraftError(issue: .invalidFilledControl))
        }
        palette.increased[JimmyThemeRole.onAccent.rawValue] = bestInk(on: highFill).string
        if let problem = issue(palette, scheme: scheme, increased: true) { return .failure(DraftError(issue: problem)) }
        return .success(palette)
    }

    private static func nearest(_ color: JimmyThemeRGB, over bases: [JimmyThemeRGB], minimum: Double) -> JimmyThemeRGB? {
        if bases.allSatisfy({ color.contrast($0) >= minimum }) { return color }
        for step in 1...255 {
            for ink in [JimmyThemeRGB.black, .white] {
                let candidate = color.blended(toward: ink, amount: Double(step) / 255)
                if bases.allSatisfy({ candidate.contrast($0) >= minimum }) { return candidate }
            }
        }
        return nil
    }

    private static func bestInk(on fill: JimmyThemeRGB) -> JimmyThemeRGB {
        fill.contrast(.white) > fill.contrast(.black) ? .white : .black
    }

    struct DraftError: Error { let issue: Issue }
}
