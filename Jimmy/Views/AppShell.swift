import SwiftUI

extension EnvironmentValues {
    @Entry var shellTab: ShellTab? = nil
}

/// Queue, Library and Search, with the mini player as the tab bar's bottom accessory.
struct AppShell: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.jimmyTheme) private var theme
    @Bindable private var shell = ShellStore.shared
    @ObservedObject private var audioImporter = LocalAudioImporter.shared
    @Bindable private var onboarding = Onboarding.shared
    /// The last tab open, so a relaunch comes back to it even after the app was quit.
    @State private var queueArtworkHandoff = QueueArtworkHandoff()
    @State private var miniPlayerArtwork = MiniPlayerArtwork()
    @State private var coverCollapse = NowPlayingCoverCollapse()
    /// Still true while Now Playing animates away, when an alert raised over it would be lost.
    @State private var isNowPlayingOnScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("selectedTab") private var savedTab = ShellTab.queue.rawValue

    var body: some View {
        TabView(selection: Binding(get: { shell.selectedTab }, set: { shell.handleUserSelectedTab($0) })) {
            Tab("Queue", systemImage: "list.bullet", value: ShellTab.queue) {
                NavigationStack { QueueView() }
                    .environment(\.shellTab, .queue)
                    .shareLinkHost()
            }
            Tab("Library", systemImage: "music.note.list", value: ShellTab.library) {
                NavigationStack { LibraryView() }
                    .environment(\.shellTab, .library)
                    .shareLinkHost()
            }
            Tab(value: ShellTab.search, role: .search) {
                NavigationStack { DiscoverView() }
                    .environment(\.shellTab, .search)
                    .shareLinkHost()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(shell.pinsBottomBarForSelectedTab ? .never : .onScrollDown)
        .tabViewBottomAccessory(isEnabled: appModel.playback?.currentEpisode != nil) {
            NativeMiniPlayerView(artwork: miniPlayerArtwork) {
                Task { await MiniPlayerTip.openedNowPlaying.donate() }
                shell.present(.nowPlaying)
            }
        }
        .environment(queueArtworkHandoff)
        .overlay { QueueArtworkFlightOverlay(handoff: queueArtworkHandoff) }
        .onChange(of: shell.selectedTab) { _, _ in queueArtworkHandoff.invalidate() }
        .onChange(of: shell.presentation) { _, presentation in
            queueArtworkHandoff.invalidate()
            if presentation == .nowPlaying { isNowPlayingOnScreen = true }
        }
        .onChange(of: shell.sheet) { _, _ in queueArtworkHandoff.invalidate() }
        .onChange(of: reduceMotion) { _, _ in queueArtworkHandoff.invalidate() }
        .onChange(of: appModel.playback?.currentEpisode?.id) { _, id in
            queueArtworkHandoff.playbackChanged(to: id)
        }
        .modifier(OutcomeAnnouncements())
        .modifier(PlaybackFailureAlert(isEnabled: !isCovered))
        .modifier(LinkFollowStatus(
            isCovered: isCovered,
            bottomInset: toastInset
        ))
        .toastHost(bottomInset: toastInset)
        .nowPlayingZoomPresentation(
            isPresented: shell.presentation == .nowPlaying,
            onDismiss: {
                shell.clearPresentation()
                isNowPlayingOnScreen = false
            },
            content: {
                ExpandedNowPlayingView {
                    shell.clearPresentation()
                }
                .font(.jimmy(.body))
                .environment(ShellStore.shared)
                .environment(InteractionLatencyTracker.shared)
                .environment(appModel)
                .environment(\.nowPlayingCoverCollapse, coverCollapse)
                // UIKit hosts Now Playing, outside the scene's environment, so it needs the phase handed down.
                .environment(\.scenePhase, scenePhase)
                .jimmyThemeScope(theme)
            }
        )
        .environment(\.nowPlayingCoverCollapse, coverCollapse)
        .onAppear {
            // Demo screenshots always start on Queue.
            guard !DemoLibrary.isRequested(), let tab = ShellTab(rawValue: savedTab), tab != shell.selectedTab else { return }
            shell.handleUserSelectedTab(tab)
        }
        .onChange(of: shell.selectedTab) { _, tab in savedTab = tab.rawValue }
        .fullScreenCover(isPresented: $onboarding.isPresented) {
            OnboardingView()
        }
        .sheet(item: $shell.sheet) { sheet in
            switch sheet {
            case .settings:
                NavigationStack { settingsRoot }
                    .jimmyThemeScope(theme)
            case .addByURL:
                ManualImportView()
            case .stats:
                NavigationStack { ListeningStatsView().toolbar { doneButton } }
            case .feedback:
                FeedbackFormView()
            }
        }
        .alert("Couldn't import audio", isPresented: Binding(
            get: { audioImporter.sharedFileFailure != nil },
            set: { if !$0 { audioImporter.sharedFileFailure = nil } }
        )) {
            Button("OK") { audioImporter.sharedFileFailure = nil }
        } message: {
            Text(audioImporter.sharedFileFailure?.localizedDescription ?? "")
        }
        .sheet(isPresented: Binding(
            get: { audioImporter.pendingURL != nil },
            set: { if !$0 { audioImporter.pendingURL = nil } }
        )) {
            if let url = audioImporter.pendingURL {
                LocalAudioImportView(
                    audioURL: url,
                    onSuccess: { _ in audioImporter.pendingURL = nil },
                    onCancel: { audioImporter.pendingURL = nil }
                )
                .presentationDetents([.medium, .large])
            }
        }
    }

    /// Something is presented over the shell. An alert raised here would close it, so alerts wait.
    private var isCovered: Bool {
        onboarding.isPresented || shell.sheet != nil || audioImporter.pendingURL != nil
            || shell.presentation != nil || isNowPlayingOnScreen
    }

    private var toastInset: CGFloat { appModel.playback?.currentEpisode != nil ? 148 : 96 }

    @ViewBuilder
    private var settingsRoot: some View {
        #if DEBUG
        if ThemePreviewFixture.opensPicker { JimmyThemePicker(initialChoice: ThemePreviewFixture.launchPreview) }
        else { SettingsView().toolbar { doneButton } }
        #else
        SettingsView().toolbar { doneButton }
        #endif
    }

    private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { shell.sheet = nil }
        }
    }
}

/// Library's `ellipsis.circle` menu: everything that isn't a tab.
struct ShellMenu<Extra: View>: View {
    @Environment(ShellStore.self) private var shell
    private let extra: Extra

    /// `extra` is a screen's own actions, shown first in the same menu, so a screen never has two "More" buttons.
    init(@ViewBuilder extra: () -> Extra) {
        self.extra = extra()
    }

    var body: some View {
        Menu("More", systemImage: "ellipsis.circle") {
            extra
            Button("Settings", systemImage: "gearshape") { shell.sheet = .settings }
            Button("Import from Another App", systemImage: "square.and.arrow.down") { shell.presentImport() }
            Button("Add Podcast by URL", systemImage: "link") { shell.sheet = .addByURL }
            Button("Listening Stats", systemImage: "chart.bar") { shell.sheet = .stats }
            Button("Send Feedback", systemImage: "envelope") { shell.sheet = .feedback }
        }
        .accessibilityIdentifier("shell.more")
    }
}

extension ShellMenu where Extra == EmptyView {
    init() { self.init { EmptyView() } }
}
