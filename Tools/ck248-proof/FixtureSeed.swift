import Foundation
import GRDB

/// Compiled into JimmyKit only in the disposable hosted proof checkout.
public nonisolated enum CK248FixtureSeed {
    public static func copyV26(original: URL, destination: URL, enclosure: URL) throws {
        let feed = enclosure.deletingLastPathComponent().appendingPathComponent("followed.xml")
        let show = Podcast(id: FeedIDs.generatePodcastID(from: feed), title: "Followed A",
                           cleanTitle: "Followed A", author: "CK248 Fixture", feedURL: feed)
        let a1 = Episode(id: FeedIDs.generateEpisodeID(feedURL: feed, audioURL: enclosure, title: "CK248 A1", publishedDate: nil),
                         podcastID: show.id, title: "CK248 A1", audioURL: enclosure, duration: 90)
        let a2 = Episode(podcastID: show.id, title: "CK248 A2",
                         audioURL: feed.deletingLastPathComponent().appendingPathComponent("a2.wav"), duration: 90)
        let queue = try DatabaseQueue(path: original.path)
        var migrator = DatabaseMigrator()
        LegacyMigrations.register(on: &migrator)
        Migrations.register(on: &migrator, legacy: nil)
        try migrator.migrate(queue, upTo: "v26_audio_analysis")
        try queue.write { db in
            try show.insert(db)
            try a1.insert(db)
            try a2.insert(db)
            try QueueEntry(episodeID: a1.id, position: 1).insert(db)
            try QueueEntry(episodeID: a2.id, position: 2).insert(db)
        }
        try queue.close()
        try FileManager.default.copyItem(at: original, to: destination)
    }
}
