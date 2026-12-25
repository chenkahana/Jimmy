import Foundation
import UIKit

/// The apps Jimmy can import from, each with the lowest-effort path it allows. See
/// `docs/research/onboarding-import.md` for what each one exports and why.
enum ImportSource: String, CaseIterable, Identifiable, Hashable {
    case applePodcasts
    case spotify
    case overcast
    case pocketCasts
    case castro
    case otherApp

    var id: Self { self }

    var name: String {
        switch self {
        case .applePodcasts: "Apple Podcasts"
        case .spotify: "Spotify"
        case .overcast: "Overcast"
        case .pocketCasts: "Pocket Casts"
        case .castro: "Castro"
        case .otherApp: String(localized: "Another App")
        }
    }

    /// What comes over, for the source list.
    var carries: String {
        switch self {
        case .applePodcasts: String(localized: "Shows on iPhone; played episodes and progress too, with a Mac")
        case .spotify: String(localized: "Shows, saved episodes and progress")
        case .overcast: String(localized: "Shows, played episodes and progress")
        case .pocketCasts: String(localized: "Shows")
        case .castro: String(localized: "Shows")
        case .otherApp: String(localized: "Shows, from an OPML file")
        }
    }

    /// How it gets here, shown on the source's screen.
    var summary: String {
        switch self {
        case .applePodcasts:
            String(localized: """
                Apple Podcasts has no export, so Jimmy brings a shortcut that reads the shows you follow \
                and hands them back here. With any Mac signed in with your Apple ID, played \
                episodes and progress can come too.
                """)
        case .spotify where SpotifyConfig.isConfigured:
            String(localized: """
                Sign in once and Jimmy adds your saved shows, then puts your saved episodes in the Queue \
                where you left off.
                """)
        case .spotify:
            String(localized: """
                Spotify can send you a copy of your library. Jimmy adds your saved shows and puts your \
                saved episodes in the Queue.
                """)
        case .overcast:
            String(localized: "Overcast's website exports your shows with every played episode and where you stopped, in one file.")
        case .pocketCasts:
            String(localized: "Pocket Casts exports your shows as an OPML file.")
        case .castro:
            String(localized: "Castro exports your shows as an OPML file.")
        case .otherApp:
            String(localized: "Most podcast apps can export an OPML file. Look for Export or OPML in the app's settings.")
        }
    }

    /// The exact steps in the other app, ending with the file or clipboard in Jimmy's hands.
    var steps: [String] {
        switch self {
        case .applePodcasts:
            [
                String(localized: "Tap Add Shortcut, choose Shortcuts, then tap Add Shortcut."),
                String(localized: "Tap Move Podcasts to Jimmy and allow it to use Podcasts."),
                String(localized: "Jimmy opens and adds every show you follow.")
            ]
        case .spotify:
            [
                String(localized: "On spotify.com, open Account, then Privacy Settings."),
                String(localized: "Under Download Your Data, tick Account Data and tap Request Data."),
                String(localized: "When Spotify emails you (up to 5 days), download and unzip the file."),
                String(localized: "Tap Choose Files and pick YourLibrary.json and any StreamingHistory_podcast files.")
            ]
        case .overcast:
            [
                String(localized: "In Safari, go to overcast.fm/account and sign in."),
                String(localized: "Under Export Your Data, tap All Data."),
                String(localized: "Tap Download, so the file lands in Files."),
                String(localized: "Come back and tap Choose File.")
            ]
        case .pocketCasts:
            [
                String(localized: "Open Pocket Casts and go to the Profile tab."),
                String(localized: "Tap Settings, then Import & Export OPML."),
                String(localized: "Tap Save File and save it to Files, or share it to Jimmy."),
                String(localized: "Come back and tap Choose File.")
            ]
        case .castro:
            [
                String(localized: "Open Castro and tap Settings."),
                String(localized: "Tap User Data, then Export Subscriptions."),
                String(localized: "Save the file to Files, or share it to Jimmy."),
                String(localized: "Come back and tap Choose File.")
            ]
        case .otherApp:
            [
                String(localized: "In your podcast app's settings, find Export, Export OPML or Backup."),
                String(localized: "Save the file to Files, or share it to Jimmy."),
                String(localized: "Come back and tap Choose File.")
            ]
        }
    }

    /// The app's URL scheme, to tell whether it's on this iPhone. Listed in
    /// `LSApplicationQueriesSchemes`.
    private var scheme: String? {
        switch self {
        case .applePodcasts: "podcasts"
        case .spotify: "spotify"
        case .overcast: "overcast"
        case .pocketCasts: "pktc"
        case .castro: "castro"
        case .otherApp: nil
        }
    }

    /// Where the steps start: the app, Shortcuts for Apple Podcasts, Overcast's website.
    var startURL: URL? {
        switch self {
        case .applePodcasts: ApplePodcastsShortcut.runURL
        case .overcast: URL(string: "https://overcast.fm/account")
        default: scheme.flatMap { URL(string: "\($0)://") }
        }
    }

    var startTitle: String {
        switch self {
        case .applePodcasts: String(localized: "Run Shortcut Again")
        case .overcast: String(localized: "Open overcast.fm")
        default: String(localized: "Open \(name)")
        }
    }

    /// Whether the app is on this iPhone.
    @MainActor
    var isInstalled: Bool {
        guard let url = scheme.flatMap({ URL(string: "\($0)://") }) else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Sources in the order the start screen shows them, apps on this iPhone first.
    @MainActor
    static func ordered() -> (installed: [ImportSource], others: [ImportSource]) {
        let installed = allCases.filter(\.isInstalled)
        return (installed, allCases.filter { !installed.contains($0) })
    }
}

/// "Move Podcasts to Jimmy": Get Podcasts from Library, then each show's feed URL and name, opened
/// as `jimmy://import?text=…`. Built and signed by `Tools/shortcut/build.sh`.
enum ApplePodcastsShortcut {
    static let name = "Move Podcasts to Jimmy"

    /// The signed shortcut in the app bundle, shared into Shortcuts.
    static var fileURL: URL? {
        Bundle.main.url(forResource: name, withExtension: "shortcut")
    }

    /// Runs it once it's been added.
    static var runURL: URL? {
        var components = URLComponents(string: "shortcuts://run-shortcut")
        components?.queryItems = [URLQueryItem(name: "name", value: name)]
        return components?.url
    }
}
