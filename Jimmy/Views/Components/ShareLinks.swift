import SwiftUI
import JimmyKit

/// Share and Copy Link for every show and episode. It finds one link at the preferred source; if there
/// isn't one it says why and lets the listener pick another, for this item only.
@Observable
@MainActor
final class ShareLinkPresenter {
    enum Action { case share, copy }

    struct Request {
        let target: ShareTarget
        let action: Action
        var source: ShareSource
    }

    struct Choice {
        let request: Request
        let reason: ShareUnavailableReason
        let alternatives: [ShareAlternative]
        let canAddSpotifyLink: Bool
        let canFindOnApple: Bool

        var title: String {
            request.source == .rss ? String(localized: "No Publisher Link") : String(localized: "No \(request.source.title) Link")
        }
    }

    struct SharedLink: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private(set) var isFinding = false
    var choice: Choice?
    var sharedLink: SharedLink?
    /// The request waiting for a pasted Spotify link.
    var spotifyRequest: Request?
    var spotifyText = ""
    private var search: Task<Void, Never>?

    func start(_ target: ShareTarget, _ action: Action, appModel: AppModel) {
        find(Request(target: target, action: action, source: ShareSource.stored()), appModel: appModel)
    }

    func find(_ request: Request, appModel: AppModel) {
        search?.cancel()
        isFinding = true
        search = Task {
            let outcome = await appModel.shareLink(for: request.target, source: request.source)
            guard !Task.isCancelled else { return }
            isFinding = false
            switch outcome.resolution {
            case .link(let url):
                finish(url, request.action)
            case .unavailable(let reason, let alternatives):
                choice = Choice(
                    request: request, reason: reason, alternatives: alternatives,
                    canAddSpotifyLink: request.source == .spotify && outcome.isStored,
                    canFindOnApple: outcome.canFindOnApple
                )
            }
        }
    }

    func cancel() {
        search?.cancel()
        isFinding = false
    }

    func finish(_ url: URL, _ action: Action) {
        switch action {
        case .share:
            sharedLink = SharedLink(url: url)
        case .copy:
            UIPasteboard.general.string = url.absoluteString
            ToastCenter.shared.show(String(localized: "Link copied"))
        }
    }

    func addSpotifyLink(_ request: Request, appModel: AppModel) {
        let text = spotifyText.trimmingCharacters(in: .whitespacesAndNewlines)
        spotifyText = ""
        Task {
            if let url = URL(string: text), await appModel.saveSpotifyLink(url, for: request.target) {
                find(request, appModel: appModel)
            } else {
                choice = Choice(request: request, reason: .invalidSpotifyLink, alternatives: [],
                                canAddSpotifyLink: true, canFindOnApple: false)
            }
        }
    }
}

/// "Share" and "Copy Link", for a menu. They need a `shareLinkHost()` above them.
struct ShareLinkButtons: View {
    let target: ShareTarget
    @Environment(AppModel.self) private var appModel
    @Environment(ShareLinkPresenter.self) private var presenter: ShareLinkPresenter?

    var body: some View {
        Button("Share", systemImage: "square.and.arrow.up") {
            presenter?.start(target, .share, appModel: appModel)
        }
        Button("Copy Link", systemImage: "link") {
            presenter?.start(target, .copy, appModel: appModel)
        }
    }
}

extension View {
    /// Presents what `ShareLinkButtons` inside this view start. A sheet needs its own.
    func shareLinkHost() -> some View { modifier(ShareLinkHost()) }
}

private struct ShareLinkHost: ViewModifier {
    @State private var presenter = ShareLinkPresenter()
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        content
            .environment(presenter)
            .overlay {
                if presenter.isFinding { FindingLink(cancel: presenter.cancel) }
            }
            .confirmationDialog(
                presenter.choice?.title ?? "",
                isPresented: isPresented(\.choice),
                titleVisibility: .visible,
                presenting: presenter.choice
            ) { choice in
                ForEach(choice.alternatives, id: \.url) { alternative in
                    Button(alternative.title) { presenter.finish(alternative.url, choice.request.action) }
                }
                if choice.canFindOnApple {
                    Button("Find on Apple Podcasts") {
                        var request = choice.request
                        request.source = .applePodcasts
                        presenter.find(request, appModel: appModel)
                    }
                }
                if choice.canAddSpotifyLink {
                    Button("Add Spotify Link…") { presenter.spotifyRequest = choice.request }
                }
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                Text(choice.reason.message(isEpisode: choice.request.target.isEpisode))
            }
            .alert("Add Spotify Link", isPresented: isPresented(\.spotifyRequest), presenting: presenter.spotifyRequest) { request in
                TextField("https://open.spotify.com/…", text: $presenter.spotifyText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("Save") { presenter.addSpotifyLink(request, appModel: appModel) }
                Button("Cancel", role: .cancel) { presenter.spotifyText = "" }
            } message: { request in
                Text(request.target.isEpisode
                    ? "In Spotify, open this episode, copy its link, and paste it here."
                    : "In Spotify, open this show, copy its link, and paste it here.")
            }
            .sheet(item: $presenter.sharedLink) { link in
                ShareSheet(items: [link.url])
                    .presentationDetents([.medium, .large])
            }
    }

    private func isPresented<Value>(_ value: ReferenceWritableKeyPath<ShareLinkPresenter, Value?>) -> Binding<Bool> {
        Binding(get: { presenter[keyPath: value] != nil }, set: { if !$0 { presenter[keyPath: value] = nil } })
    }
}

/// Shown only when finding the link takes long enough to notice.
private struct FindingLink: View {
    let cancel: () -> Void
    @State private var isVisible = false

    var body: some View {
        VStack {
            if isVisible {
                HStack(spacing: JimmyDesign.Spacing.md) {
                    ProgressView()
                    Text("Finding link…")
                    Button("Cancel", action: cancel)
                }
                .font(.jimmy(.subheadline, weight: .medium))
                .padding(.horizontal, JimmyDesign.Spacing.lg)
                .padding(.vertical, JimmyDesign.Spacing.md)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            isVisible = true
            AccessibilityService.shared.announce(String(localized: "Finding link"))
        }
    }
}
