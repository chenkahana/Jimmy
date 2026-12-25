import Foundation
import JimmyKit

/// The preferences a full backup carries, and how each is read back. Export and restore both use this table, so a
/// file can't set anything else.
enum BackupSettings {
    enum Kind {
        case flag
        case number(ClosedRange<Double>)
        case choice([String])
        case text
    }

    static let kinds: [String: Kind] = [
        "playbackSpeed": .number(Double(PlaybackSpeed.min)...Double(PlaybackSpeed.max)),
        "skipForwardDuration": .number(1...300),
        "skipBackwardDuration": .number(1...300),
        "appearanceMode": .choice(["system", "light", "dark"]),
        "episodeSwipeAction": .text,
        "queueSwipeAction": .text,
        "autoRestoreLastEpisode": .flag,
        "highContrastMode": .flag,
        VolumeBoost.defaultsKey: .choice(VolumeBoost.allCases.map(\.rawValue)),
        Playback.voiceClarityDefaultsKey: .flag,
        Playback.skipSilenceDefaultsKey: .flag
    ]

    static func export(from defaults: UserDefaults) -> [String: String] {
        kinds.keys.reduce(into: [:]) { settings, key in
            if let value = defaults.object(forKey: key) { settings[key] = "\(value)" }
        }
    }

    /// Leaves a preference as it is when the file has no usable value for it.
    static func restore(_ settings: [String: String], to defaults: UserDefaults) {
        for (key, kind) in kinds {
            guard let text = settings[key] else { continue }
            switch kind {
            case .flag:
                if let flag = flag(text) { defaults.set(flag, forKey: key) }
            case .number(let range):
                if let number = Double(text), range.contains(number) { defaults.set(number, forKey: key) }
            case .choice(let values):
                if values.contains(text) { defaults.set(text, forKey: key) }
            case .text:
                defaults.set(text, forKey: key)
            }
        }
    }

    /// Backups hold flags as "1" and "0", the way a stored Bool describes itself.
    private static func flag(_ text: String) -> Bool? {
        switch text {
        case "1", "true": true
        case "0", "false": false
        default: nil
        }
    }
}
