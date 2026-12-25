import SwiftUI
import JimmyKit
import UniformTypeIdentifiers
import os

/// A file for the share sheet. `.sheet(item:)` presents it with its URL already set, where
/// `sheet(isPresented:)` could open on a stale nil URL the first time and show a blank sheet.
private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Settings as a grouped `Form`. It has no `NavigationStack` of its own, so it works as a tab root
/// and inside a sheet's `NavigationStack`.
struct SettingsView: View {
    private let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "SettingsView")
    @StateObject private var viewModel = SettingsViewModel.shared
    @Environment(JimmyThemeStore.self) private var themeStore
    @AppStorage(ShareSource.defaultsKey) private var shareSource = ShareSource.rss
    @State private var showingBackupImport = false
    @State private var showingJSONImport = false
    @State private var importPill: ImportPillState?
    @State private var sharedFile: SharedFile?
    @State private var showingAssistant = false
    @State private var confirmingClearNewBadges = false
    @State private var showingAppleHistoryImport = false

    private static let playbackSpeeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private static let skipBackIntervals: [Double] = [10, 15, 30, 45]
    private static let skipForwardIntervals: [Double] = [10, 15, 30, 45, 60]

    private static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? String(localized: "Unknown")
        guard let build = info?["CFBundleVersion"] as? String, build != version else { return version }
        return "\(version) (\(build))"
    }()

    var body: some View {
        Form {
            appearanceSection
            playbackSection
            librarySection
            // One file importer per view: SwiftUI drops all but one when they share a view.
            sharingSection
                .fileImporter(
                    isPresented: $showingBackupImport,
                    allowedContentTypes: [.json]
                ) { result in
                    switch result {
                    case .success(let url):
                        Task {
                            importPill = .working(name: url.lastPathComponent)
                            do {
                                let counts = try await BackupService.shared.importBackup(from: url)
                                showImportPill(.done(text: String(localized: "Restored \(counts.podcasts) podcasts")))
                            } catch {
                                showImportPill(.failed(text: String(localized: "Import failed")))
                                viewModel.showAlert(.jsonImport(String(localized: "Import failed: \(error.localizedDescription)")))
                            }
                        }
                    case .failure(let error):
                        viewModel.showAlert(.jsonImport(String(localized: "Error selecting file: \(error.localizedDescription)")))
                    }
                }
            syncSection
            backupSection
                .fileImporter(
                    isPresented: $showingJSONImport,
                    allowedContentTypes: [.json, .plainText, .data, .text]
                ) { result in
                    switch result {
                    case .success(let url):
                        Task {
                            importPill = .working(name: url.lastPathComponent)
                            if await viewModel.importFromJSON(fileURL: url) {
                                showImportPill(.done(text: String(localized: "Imported")))
                            } else {
                                showImportPill(.failed(text: String(localized: "Nothing imported")))
                            }
                        }
                    case .failure(let error):
                        viewModel.showAlert(.jsonImport(String(localized: "Error selecting file: \(error.localizedDescription)")))
                    }
                }
            assistantSection
            aboutSection
            #if DEBUG
            developerSection
            #endif
            unfollowSection
        }
        .jimmyThemeCanvas(scrolls: true)
        .navigationTitle("Settings")
        #if DEBUG
        .task { await runImportPillDemoIfRequested() }
        #endif
        .safeAreaInset(edge: .bottom) {
            if let importPill {
                ImportPill(state: importPill)
                    .padding(.bottom, 8)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showingAssistant) {
            NavigationStack {
                AssistantView()
            }
        }
        .sheet(isPresented: $viewModel.showingFeedbackForm) {
            FeedbackFormView()
        }
        .sheet(isPresented: $viewModel.showingManualImport) {
            ManualImportView()
        }
        .sheet(isPresented: $showingAppleHistoryImport) {
            AppleHistoryImportView()
        }
        .sheet(item: $sharedFile) { file in
            ShareSheet(items: [file.url])
        }
        .alert(
            alertTitle(),
            isPresented: Binding(
                get: { viewModel.activeAlert != nil },
                set: { if !$0 { viewModel.dismissAlert() } }
            )
        ) {
            alertButtons()
        } message: {
            alertMessage()
        }
        .alert(
            "Unfollow All Shows?",
            isPresented: $viewModel.showClearSubscriptionsConfirmation
        ) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                Task {
                    await viewModel.clearAllSubscriptions()
                }
            }
        } message: {
            Text("This unfollows every show and clears your queue. It can't be undone.")
        }
        .confirmationDialog(
            "Clear New Episode Badges?",
            isPresented: $confirmingClearNewBadges,
            titleVisibility: .visible
        ) {
            Button("Clear Badges", role: .destructive, action: clearNewEpisodeBadges)
        } message: {
            Text("Every show loses its new-episode dot. Episodes stay unplayed and keep their progress.")
        }
    }

    // MARK: - Sections

    private var playbackSection: some View {
        Section {
            Picker("Playback Speed", selection: $viewModel.playbackSpeed) {
                // A speed set in Now Playing between the presets shows here too.
                let speeds = Set(Self.playbackSpeeds + [viewModel.playbackSpeed]).sorted()
                ForEach(speeds, id: \.self) { speed in
                    Text(speed.formatted(.number) + "×").tag(speed)
                }
            }
            Picker("Skip Back", selection: $viewModel.skipBackwardDuration) {
                ForEach(Self.skipBackIntervals, id: \.self) { seconds in
                    Text("\(Int(seconds)) seconds").tag(seconds)
                }
            }
            Picker("Skip Forward", selection: $viewModel.skipForwardDuration) {
                ForEach(Self.skipForwardIntervals, id: \.self) { seconds in
                    Text("\(Int(seconds)) seconds").tag(seconds)
                }
            }
            Picker("Volume Boost", selection: $viewModel.volumeBoost) {
                Text("Off").tag(VolumeBoost.off)
                Text("Normal").tag(VolumeBoost.normal)
                Text("High").tag(VolumeBoost.high)
            }
            Toggle("Voice Clarity", isOn: $viewModel.voiceClarity)
            Toggle("Skip Silence", isOn: $viewModel.skipSilence)
            Toggle("Auto-Load Last Episode", isOn: $viewModel.autoRestoreLastEpisode)
        } header: {
            Text("Playback")
        } footer: {
            footer("""
                Volume Boost evens out quiet and loud shows. High is louder still, for noisy places. \
                Voice Clarity trims rumble and lifts speech slightly. \
                Skip Silence jumps over long pauses in downloaded episodes, once Jimmy has analyzed them. \
                Auto-Load Last Episode opens your last episode when Jimmy starts.
                """)
        }
        .pickerStyle(.menu)
    }

    private var appearanceSection: some View {
        Section {
            NavigationLink {
                JimmyThemePicker()
            } label: {
                LabeledContent {
                    Text(themeStore.selectedName)
                } label: {
                    Text("Theme")
                }
            }
            .accessibilityIdentifier("settings.theme")
            Toggle("High Contrast Mode", isOn: $viewModel.highContrastMode)
        } header: {
            Text("Appearance")
        } footer: {
            footer("High Contrast Mode sets text in a heavier weight across Jimmy.")
        }
    }

    private var librarySection: some View {
        Section {
            Button("Add Podcast by URL") {
                viewModel.showingManualImport = true
            }
            Button("Clear New Episode Badges") {
                confirmingClearNewBadges = true
            }
        } header: {
            Text("Library")
        } footer: {
            footer("""
                Clearing badges removes the dot from show artwork in Library without marking anything played. \
                Episodes published afterwards bring it back.
                """)
        }
    }

    private var sharingSection: some View {
        Section {
            Picker("Preferred Source", selection: $shareSource) {
                ForEach(ShareSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .accessibilityIdentifier("settings.share-source")
        } header: {
            Text("Sharing")
        } footer: {
            footer("""
                Share and Copy Link send one link to this source, for shows and episodes. \
                If it has no link, Jimmy asks before using another. \
                Apple Podcasts links are looked up by show title; private feeds are never looked up or shared.
                """)
        }
        .pickerStyle(.menu)
    }

    private var syncSection: some View {
        Section {
            Toggle("iCloud Sync", isOn: $viewModel.iCloudSyncEnabled)
                .accessibilityIdentifier("settings.icloud-sync")
        } header: {
            Text("Sync")
        } footer: {
            switch viewModel.iCloudSyncEnabled ? AppModel.current?.cloudSync.problem : nil {
            case .needsUpdate:
                footer("Another device has a newer version of Jimmy. Update Jimmy here to go on syncing.")
            case .full:
                footer("iCloud has no room left for Jimmy's data, so the latest changes may not reach your other devices.")
            case nil:
                footer("""
                    Keeps the shows you follow, your queue and where you are in each episode the same on every device \
                    with your Apple Account. Changes can take a minute to arrive.
                    """)
            }
        }
    }

    private var backupSection: some View {
        Section {
            Button("Export Full Backup") {
                exportFullBackup()
            }
            Button("Restore from Backup") {
                showingBackupImport = true
            }
            Button("Import from Another App") {
                ShellStore.shared.presentImport()
            }
            Button("Import Apple Podcasts History") {
                showingAppleHistoryImport = true
            }
            progressButton("Import Show List (JSON)", isLoading: viewModel.isJSONImporting) {
                showingJSONImport = true
            }
            Button("Export Subscriptions (OPML)") {
                exportSubscriptions()
            }
        } header: {
            Text("Backup & Transfer")
        } footer: {
            footer("""
                A full backup holds your shows, playback state and bookmarks, \
                and Restore from Backup brings them back. \
                Apple Podcasts History marks the episodes you played there as played here, for shows you follow. \
                A JSON show list has title, publisher and url fields for each show. \
                OPML lists your shows for other podcast apps.
                """)
        }
    }

    #if DEBUG
    /// Proof hook for screenshots and video (craft rule 24). `JIMMY_IMPORT_PILL_DEMO` is
    /// working, done, failed or cycle; the first three hold that state, cycle walks through them.
    private func runImportPillDemoIfRequested() async {
        guard let mode = ProcessInfo.processInfo.environment["JIMMY_IMPORT_PILL_DEMO"] else { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        switch mode {
        case "working": importPill = .working(name: "JimmyBackup.json")
        case "done": importPill = .done(text: "Restored 12 podcasts")
        case "failed": importPill = .failed(text: "Import failed")
        default:
            importPill = .working(name: "JimmyBackup.json")
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            importPill = .done(text: "Restored 12 podcasts")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            importPill = nil
        }
    }
    #endif

    private func showImportPill(_ state: ImportPillState) {
        withAnimation { importPill = state }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation { importPill = nil }
        }
    }

    private var assistantSection: some View {
        Section {
            Button("Assistant") {
                showingAssistant = true
            }
        } footer: {
            footer("Ask Jimmy to play, queue, search, follow or set a sleep timer.")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: Self.appVersion)
            repositoryLink("Privacy Policy", path: "docs/privacy.md")
            NavigationLink("Open-source licenses") {
                List {
                    repositoryLink("Mozilla Public License 2.0", path: "LICENSE")
                    repositoryLink("Third-party notices", path: "THIRD_PARTY_NOTICES.md")
                }
                .navigationTitle("Open-source licenses")
            }
            Button("Send Feedback") {
                viewModel.showingFeedbackForm = true
            }
        }
    }

    /// A link to a file on the public repository's main branch.
    @ViewBuilder
    private func repositoryLink(_ title: LocalizedStringKey, path: String) -> some View {
        if let url = URL(string: "https://github.com/chenkahana/Jimmy/blob/main/\(path)") {
            Link(title, destination: url)
        }
    }

    #if DEBUG
    private var developerSection: some View {
        Section {
            NavigationLink("Listening Stats") {
                ListeningStatsView()
            }
            Button("Clear Episode Cache", role: .destructive) {
                Task {
                    await viewModel.clearEpisodeCache()
                }
            }
            Button("Reset All Data", role: .destructive) {
                viewModel.showAlert(.resetData)
            }
        } header: {
            Text("Developer")
        } footer: {
            footer("Debug builds only.")
        }
    }
    #endif

    private var unfollowSection: some View {
        Section {
            Button("Unfollow All Shows", role: .destructive) {
                viewModel.showClearSubscriptionsConfirmation = true
            }
        } footer: {
            footer("Unfollowing all shows removes every show and empties your queue.")
        }
    }

    // MARK: - Rows

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.jimmy(.footnote))
            .foregroundStyle(JimmyDesign.Palette.mutedText)
    }

    private func progressButton(_ title: LocalizedStringKey, isLoading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if isLoading {
                    ProgressView()
                }
            }
        }
        .disabled(isLoading)
    }

    private func clearNewEpisodeBadges() {
        Task {
            do {
                guard let store = AppModel.current?.readyStore else { throw AppModelError.storeNotReady }
                let cleared = try await store.markAllEpisodesSeen()
                showImportPill(.done(text: cleared == 0 ? String(localized: "No new episodes") : String(localized: "Badges cleared")))
            } catch {
                logger.error("Clearing new-episode badges failed: \(error)")
            }
        }
    }

    private func exportFullBackup() {
        Task {
            do {
                sharedFile = try await SharedFile(url: BackupService.shared.exportBackup())
            } catch {
                logger.error("Backup export failed: \(error)")
            }
        }
    }

    private func exportSubscriptions() {
        Task {
            do {
                guard let store = AppModel.current?.readyStore else { throw AppModelError.storeNotReady }
                sharedFile = try await SharedFile(url: SettingsViewModel.exportSubscriptions(from: store))
            } catch {
                logger.error("OPML export failed: \(error)")
            }
        }
    }

    // MARK: - Alerts

    private func alertTitle() -> LocalizedStringKey {
        switch viewModel.activeAlert {
        case .resetData:
            return "Reset All Data?"
        case .subscriptionImport:
            return "Subscription Import"
        case .jsonImport:
            return "Import"
        case .clearSubscriptions:
            return "Unfollow All Shows?"
        case .none:
            return ""
        }
    }

    @ViewBuilder
    private func alertButtons() -> some View {
        switch viewModel.activeAlert {
        case .resetData:
            Button("Cancel", role: .cancel) {
                viewModel.dismissAlert()
            }
            Button("Reset", role: .destructive) {
                Task {
                    await viewModel.resetAllData()
                }
                viewModel.dismissAlert()
            }
        case .clearSubscriptions:
            Button("Cancel", role: .cancel) {
                viewModel.dismissAlert()
            }
            Button("Clear", role: .destructive) {
                Task {
                    await viewModel.clearAllSubscriptions()
                }
                viewModel.dismissAlert()
            }
        case .subscriptionImport, .jsonImport, .none:
            Button("OK") {
                viewModel.dismissAlert()
            }
        }
    }

    private func alertMessage() -> Text {
        switch viewModel.activeAlert {
        case .resetData:
            return Text("This deletes all subscriptions, your queue and settings. It can't be undone.")
        case .subscriptionImport(let message),
             .jsonImport(let message):
            return Text(message)
        case .clearSubscriptions:
            return Text("This unfollows every show and clears your queue. It can't be undone.")
        case .none:
            return Text("")
        }
    }
}

// MARK: - Add by URL

struct ManualImportView: View {
    private let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "ManualImportView")
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var isImporting = false
    @State private var resultMessage = ""
    @State private var showingResult = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Feed URL", text: $urlText, prompt: Text("https://example.com/feed.xml"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(startImport)
                        .disabled(isImporting)
                } footer: {
                    Text("Paste a podcast's RSS feed address to follow it.")
                }
            }
            .navigationTitle("Add by URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Button("Add", action: startImport)
                            .disabled(trimmedURL.isEmpty)
                    }
                }
            }
        }
        .alert("Couldn't Add Podcast", isPresented: $showingResult) {
            Button("OK") { }
        } message: {
            Text(resultMessage)
        }
    }

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startImport() {
        guard !trimmedURL.isEmpty, !isImporting else { return }
        isImporting = true
        Task {
            await importPodcast()
        }
    }

    private func importPodcast() async {
        let trimmedURL = trimmedURL
        logger.info("Manual Import: Attempting to import URL: \(trimmedURL)")

        guard let url = URL(string: trimmedURL) else {
            logger.error("Manual Import: Invalid URL format: \(trimmedURL)")
            finish(success: false, message: String(localized: "That isn't a valid URL."))
            return
        }

        isImporting = true
        logger.info("Manual Import: Starting import from URL: \(url.absoluteString)")

        do {
            guard let podcast = try await AppModel.current?.subscribe(feedURL: url) else {
                throw AppModelError.storeNotReady
            }
            let episodeCount = (try? await AppModel.current?.readyStore?.episodes(podcastID: podcast.id).count) ?? 0
            logger.info("Manual Import: Successfully imported \(podcast.title) with \(episodeCount) episodes")
            finish(success: true, message: String(localized: "Following \(podcast.title), with \(episodeCount) episodes."))
        } catch {
            logger.error("Manual Import: Failed to import podcast: \(error.localizedDescription)")
            finish(success: false, message: error.localizedDescription)
        }
    }

    private func finish(success: Bool, message: String) {
        isImporting = false
        if success {
            // A quiet "done": close the sheet and let the toast say it.
            ToastCenter.shared.show(message)
            dismiss()
        } else {
            resultMessage = message
            showingResult = true
        }
    }
}
