import SwiftUI
import JimmyKit
import UniformTypeIdentifiers

/// Imports which episodes were played in Apple Podcasts, and how far in, from Apple's privacy
/// export. Only the history: shows not followed in Jimmy are skipped, never followed.
struct AppleHistoryImportView: View {
    private enum Phase {
        case idle
        case importing
        case done(HistoryOnlyImport.Summary)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var choosingFile = false
    @State private var phase = Phase.idle

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    step(1, "On your iPhone or Mac, sign in at [privacy.apple.com](https://privacy.apple.com).")
                    step(2, """
                        Choose Request a copy of your data, select Apple Media Services information, \
                        and submit. Apple emails you when it's ready, usually within a few days.
                        """)
                    step(3, "Download it and open the Apple Media Services zip in Files.")
                    step(4, """
                        In Stores Activity, then Apple TV and Podcast Information, \
                        pick Podcasts Playstate.csv below.
                        """)
                } header: {
                    Text("Get Your History From Apple")
                }

                Section {
                    Button {
                        choosingFile = true
                    } label: {
                        HStack {
                            Text("Choose File")
                            Spacer()
                            if case .importing = phase { ProgressView() }
                        }
                    }
                    .disabled(isImporting)
                } footer: {
                    footer("""
                        Only shows you follow in Jimmy get their history; Jimmy won't follow anything new. \
                        A Listening History.json from Podcast Export on a Mac works too.
                        """)
                }

                result
            }
            // The import keeps writing until it finishes, so the sheet stays until then.
            .interactiveDismissDisabled(isImporting)
            .navigationTitle("Apple Podcasts History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(isImporting)
                }
            }
            .fileImporter(
                isPresented: $choosingFile,
                allowedContentTypes: [.commaSeparatedText, .json, .plainText, .data]
            ) { result in
                switch result {
                case .success(let url): startImport(url)
                case .failure(let error): phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    @ViewBuilder
    private var result: some View {
        switch phase {
        case .done(let summary) where summary.entries == 0:
            Section { Text("This file has no listening history.") }
        case .done(let summary):
            Section {
                LabeledContent("Episodes matched", value: summary.matched, format: .number)
                LabeledContent("Marked played", value: summary.markedPlayed, format: .number)
                LabeledContent("In progress", value: summary.inProgress, format: .number)
                LabeledContent("Skipped", value: summary.skipped, format: .number)
                if summary.failed > 0 {
                    LabeledContent("Couldn't save", value: summary.failed, format: .number)
                }
                if summary.unreadable > 0 {
                    LabeledContent("Couldn't read from Jimmy", value: summary.unreadable, format: .number)
                }
            } header: {
                if summary.markedPlayed + summary.inProgress == 0 {
                    Text("No listening history saved")
                } else if summary.failed > 0 || summary.unreadable > 0 {
                    Text("Partially imported")
                } else {
                    Text("Imported")
                }
            } footer: {
                if summary.skipped > 0 {
                    footer(skippedReason(summary))
                }
            }
        case .failed(let message):
            Section { Text(message) }
        case .idle, .importing:
            EmptyView()
        }
    }

    private var isImporting: Bool {
        if case .importing = phase { return true }
        return false
    }

    private func startImport(_ url: URL) {
        guard let model = AppModel.current else { return }
        phase = .importing
        Task {
            do {
                phase = .done(try await ListeningHistoryImporter.importHistory(from: url, model: model))
            } catch ImportError.malformed {
                phase = .failed(String(localized: "That isn't a Podcasts Playstate.csv or Listening History.json file."))
            } catch {
                phase = .failed(String(localized: "Couldn't import: \(error.localizedDescription)"))
            }
        }
    }

    private func skippedReason(_ summary: HistoryOnlyImport.Summary) -> LocalizedStringKey {
        var parts: [String] = []
        if summary.notFollowed > 0 {
            parts.append(String(localized: "\(summary.notFollowed) from shows you don't follow in Jimmy"))
        }
        if summary.notFound > 0 {
            parts.append(String(localized: "\(summary.notFound) no longer in their show's feed"))
        }
        return "Skipped: \(parts.joined(separator: ", "))."
    }

    /// `text` is Markdown, for the privacy.apple.com link.
    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.jimmy(.subheadline, weight: .semibold))
                .foregroundStyle(JimmyDesign.Palette.mutedText)
                .monospacedDigit()
            Text(text)
        }
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.jimmy(.footnote))
            .foregroundStyle(JimmyDesign.Palette.mutedText)
    }
}
