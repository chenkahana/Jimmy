import Foundation
import JimmyKit
import SwiftUI

enum CK248Proof {
    static var enabled: Bool { ProcessInfo.processInfo.environment["CK248_CASE_ID"] != nil }
    static var rootURL: URL {
        guard let raw = ProcessInfo.processInfo.environment["CK248_LOOPBACK_PORT"],
              let port = UInt16(raw), port > 0,
              let url = URL(string: "http://127.0.0.1:\(port)/") else {
            preconditionFailure("CK248 fixture requires its loopback server")
        }
        return url
    }

    static func prepareModelPath() -> String {
        guard let raw = ProcessInfo.processInfo.environment["CK248_CASE_ID"],
              let id = UUID(uuidString: raw) else { preconditionFailure("Missing isolated CK248 case ID") }
        let folder = URL.documentsDirectory.appendingPathComponent("CK248-\(id.uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let original = folder.appendingPathComponent("untouched-v26.sqlite")
            let working = folder.appendingPathComponent("working.sqlite")
            if !FileManager.default.fileExists(atPath: working.path) {
                try CK248FixtureSeed.copyV26(original: original, destination: working,
                                             enclosure: rootURL.appendingPathComponent("same.wav"))
                print("CK248 copied v26 into \(working.lastPathComponent)")
            }
            return working.path
        } catch {
            preconditionFailure("CK248 fixture setup error: \(error)")
        }
    }
}

struct CK248ProofControls: View {
    @Environment(AppModel.self) private var model
    @State private var isPreviewOpen = false

    private var checkpoint: String {
        let order = model.queue.map(\.title).joined(separator: ",")
        let subscriptions = model.podcasts.count
        let player = model.playback?.currentEpisode?.title ?? "none"
        let playing = model.playback?.isPlaying ?? false
        let seconds = Int(model.playback?.position ?? 0)
        let retainedID = model.queue.first { $0.title == "CK248 C1" }?.id.uuidString ?? "none"
        return "queue=\(order);followed=\(subscriptions);player=\(player);playing=\(playing);position=\(seconds);c=\(retainedID)"
    }

    var body: some View {
        HStack {
            Button("Open unfollowed preview") { isPreviewOpen = true }
                .accessibilityIdentifier("ck248.open-preview")
            Spacer()
            Text("CK-248 fixture")
                .accessibilityLabel(checkpoint)
                .accessibilityIdentifier("ck248.checkpoint")
        }
        .font(.caption2)
        .padding(.horizontal, 12)
        .sheet(isPresented: $isPreviewOpen) {
            NavigationStack {
                // A proof-only route opener; RSS loading, queue action and Follow are native
                // AsyncPodcastDetailView and PreviewPodcastDetailView, not proof replacements.
                AsyncPodcastDetailView(searchResult: PodcastSearchResult(
                    id: 248, title: "Unfollowed C", author: "CK248 Fixture",
                    feedURL: CK248Proof.rootURL.appendingPathComponent("unfollowed.xml"),
                    artworkURL: nil, description: nil, genre: "", trackCount: 1
                ))
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { isPreviewOpen = false }
                            .accessibilityIdentifier("ck248.close-preview")
                    }
                }
            }
            .environment(model)
        }
    }
}
