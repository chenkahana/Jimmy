@testable import JimmyKit
import SwiftUI
import Vision
import XCTest
@testable import Jimmy

/// The lists that mix shows, rendered and read off the screen.
@MainActor
final class LibraryListScreenTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        AppModel.current = nil
        try await super.tearDown()
    }

    func testASmartPlaylistShowsTheShowAndProgressAndDropsAnEpisodeMarkedPlayed() async throws {
        let (model, episode) = try await makeModel()
        try host(NavigationStack { SmartPlaylistDetailView(playlistType: .inProgress) }.environment(model))

        try await waitForText(["Night walk", "Field Notes", "50 min left"])
        try await model.readyStore?.saveProgress(Progress(episodeID: episode.id, position: 1_800, duration: 3_600))
        try await waitForText(["30 min left"])
        await model.markPlayed(episode.id)
        try await waitForText(["No episodes"])
    }

    func testLibraryEpisodesShowTheShowAndFollowASavedPosition() async throws {
        let (model, episode) = try await makeModel()
        let defaults = UserDefaults.standard
        let savedMode = defaults.object(forKey: "libraryViewMode")
        defaults.set("Episodes", forKey: "libraryViewMode")
        defer { defaults.set(savedMode, forKey: "libraryViewMode") }
        try host(NavigationStack { LibraryView() }.environment(model).environment(ShellStore.shared))

        try await waitForText(["Night walk", "Field Notes", "50 min left"])
        try await model.readyStore?.saveProgress(Progress(episodeID: episode.id, position: 1_800, duration: 3_600))
        try await waitForText(["30 min left"])
    }

    private func makeModel() async throws -> (AppModel, JimmyKit.Episode) {
        let model = AppModel(databasePath: AppModel.temporaryDatabasePath())
        let store = try XCTUnwrap(model.readyStore)
        let show = JimmyKit.Podcast(title: "Field Notes", cleanTitle: "Field Notes", author: "Fixture",
                                    feedURL: try XCTUnwrap(URL(string: "https://example.invalid/notes.xml")))
        let episode = JimmyKit.Episode(podcastID: show.id, title: "Night walk", publishedDate: .now, duration: 3_600)
        try await store.restore(
            podcasts: [show], episodes: [episode],
            progress: [Progress(episodeID: episode.id, position: 600, duration: 3_600)], bookmarks: []
        )
        AppModel.current = model
        return (model, episode)
    }

    private func host(_ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        self.window = window
    }

    private func waitForText(_ texts: [String]) async throws {
        let window = try XCTUnwrap(window)
        var seen = ""
        for _ in 0..<30 {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            seen = try await RecognizeTextRequest().perform(on: try XCTUnwrap(image.cgImage))
                .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            if texts.allSatisfy(seen.contains) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("The page never showed \(texts), only \(seen)")
    }
}
