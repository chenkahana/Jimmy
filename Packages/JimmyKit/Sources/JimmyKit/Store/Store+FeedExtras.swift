import Foundation
import GRDB

/// The feed's source and its lazily fetched contents. This is separate from legacy episode
/// details, which remain readable when a feed has never declared these sources.
public nonisolated struct EpisodeFeedExtras: Sendable {
    public var transcript: Transcript?
    public var chaptersURL: URL?
    public var chapters: [Chapter]?
}

nonisolated extension Store {
    static func recordFeedExtras(from parsed: ParsedFeed, parsedID: UUID, for id: UUID, db: Database) throws {
        let transcript = parsed.transcripts[parsedID]
        let transcriptURL = transcript.flatMap { Self.feedExtrasURL($0.url) }
        let chaptersURL = parsed.chaptersURLs[parsedID].flatMap(Self.feedExtrasURL)
        guard transcriptURL != nil || chaptersURL != nil else { return }
        // Missing fields on an ordinary refresh do not discard previously available extras. A
        // declared replacement invalidates only its own cache, never playback/legacy details.
        try db.cachedStatement(sql: """
            INSERT INTO episode_feed_extras (episodeID, transcriptURL, transcriptFormat, chaptersURL)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(episodeID) DO UPDATE SET
                transcriptJSON = CASE WHEN excluded.transcriptURL IS NOT NULL AND
                    (excluded.transcriptURL IS NOT transcriptURL OR excluded.transcriptFormat IS NOT transcriptFormat)
                    THEN NULL ELSE transcriptJSON END,
                chaptersJSON = CASE WHEN excluded.chaptersURL IS NOT NULL AND excluded.chaptersURL IS NOT chaptersURL
                    THEN NULL ELSE chaptersJSON END,
                transcriptURL = COALESCE(excluded.transcriptURL, transcriptURL),
                transcriptFormat = COALESCE(excluded.transcriptFormat, transcriptFormat),
                chaptersURL = COALESCE(excluded.chaptersURL, chaptersURL)
            WHERE (excluded.transcriptURL IS NOT NULL AND
                   (excluded.transcriptURL IS NOT transcriptURL OR excluded.transcriptFormat IS NOT transcriptFormat))
               OR (excluded.chaptersURL IS NOT NULL AND excluded.chaptersURL IS NOT chaptersURL)
            """).execute(arguments: [id.uuidString, transcriptURL?.absoluteString,
                              transcriptURL == nil ? nil : transcript?.format.rawValue, chaptersURL?.absoluteString])
    }

    public func feedExtras(for id: UUID) async throws -> EpisodeFeedExtras? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM episode_feed_extras WHERE episodeID = ?",
                                             arguments: [id.uuidString]) else { return nil }
            let transcriptURL: String? = row["transcriptURL"]
            let transcriptFormat: String? = row["transcriptFormat"]
            let chaptersURL: String? = row["chaptersURL"]
            let transcript: Transcript?
            if let url = transcriptURL.flatMap({ URL(string: $0) }),
               let format = transcriptFormat.flatMap(TranscriptFormat.init(rawValue:)) {
                transcript = Transcript(episodeID: id, url: url, format: format,
                                        segments: Self.decodeFeedExtras(row["transcriptJSON"]))
            } else {
                transcript = nil
            }
            return EpisodeFeedExtras(transcript: transcript, chaptersURL: chaptersURL.flatMap { URL(string: $0) },
                                     chapters: Self.decodeFeedExtras(row["chaptersJSON"]))
        }
    }

    /// Return false when the source changed during the request (or the episode was deleted).
    @discardableResult
    public func cacheFeedTranscript(_ transcript: Transcript) async throws -> Bool {
        guard let segments = transcript.segments else { return false }
        let json = String(decoding: try JSONEncoder().encode(segments), as: UTF8.self)
        return try await pool.write { db in
            try db.execute(sql: """
                UPDATE episode_feed_extras SET transcriptJSON = ?
                WHERE episodeID = ? AND transcriptURL = ? AND transcriptFormat = ?
                """, arguments: [json, transcript.episodeID.uuidString, transcript.url.absoluteString, transcript.format.rawValue])
            return db.changesCount > 0
        }
    }

    @discardableResult
    public func cacheFeedChapters(_ chapters: [Chapter], for id: UUID, from url: URL) async throws -> Bool {
        let json = String(decoding: try JSONEncoder().encode(chapters), as: UTF8.self)
        return try await pool.write { db in
            try db.execute(sql: "UPDATE episode_feed_extras SET chaptersJSON = ? WHERE episodeID = ? AND chaptersURL = ?",
                           arguments: [json, id.uuidString, url.absoluteString])
            return db.changesCount > 0
        }
    }

    private static func decodeFeedExtras<T: Decodable>(_ json: String?) -> T? {
        guard let json else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    static func feedExtrasURL(_ url: URL) -> URL? {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url.absoluteURL
    }
}
