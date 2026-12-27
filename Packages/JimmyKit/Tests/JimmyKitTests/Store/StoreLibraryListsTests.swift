import Foundation
import GRDB
import Synchronization
import Testing
@testable import JimmyKit

/// The Library screen's and smart playlists' queries: what each returns, and what makes it run again.
struct StoreLibraryListsTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func makeStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-lists-\(UUID().uuidString).sqlite").path)
    }

    private func show(_ title: String = "Show", author: String = "Author", followedDaysAgo: Double = 100) -> Podcast {
        Podcast(title: title, cleanTitle: title, author: author,
                feedURL: URL(string: "https://fixture.invalid/\(UUID().uuidString).xml")!,
                createdAt: now.addingTimeInterval(-followedDaysAgo * 86_400))
    }

    private func episode(_ show: Podcast, _ title: String = "Episode", daysAgo: Double?, isNew: Bool = true) -> Episode {
        Episode(podcastID: show.id, title: title,
                publishedDate: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }, isNew: isNew)
    }

    private func save(_ podcasts: [Podcast], _ episodes: [Episode], in store: Store) async throws {
        try await store.restore(podcasts: podcasts, episodes: episodes, progress: [], bookmarks: [])
    }

    /// An episode kept only because it was queued from a show that isn't followed.
    private func retainEpisode(in store: Store, published: Date) async throws -> UUID {
        let result = try await store.appendPreviewEpisode(
            Episode(title: "Kept in Queue", audioURL: URL(string: "https://fixture.invalid/kept.mp3"), publishedDate: published),
            from: show("Not followed")
        )
        guard case .appended(let id) = result else { throw CancellationError() }
        return id
    }

    private func counts(_ store: Store) async throws -> [UUID: Int] {
        let now = now
        var iterator = store.observeNewEpisodeCounts(now: { now }).makeAsyncIterator()
        return try #require(try await iterator.next())
    }

    private func recent(_ store: Store, _ search: String = "", limit: Int = 100) async throws -> [UUID] {
        var iterator = store.observeRecentEpisodeIDs(matching: search, limit: limit).makeAsyncIterator()
        return try #require(try await iterator.next())
    }

    // MARK: - New-episode counts

    @Test func countsUnseenEpisodesSinceFollowingRegardlessOfPlayback() async throws {
        let store = try makeStore()
        let show = show()
        let started = episode(show, daysAgo: 30)
        let finished = episode(show, daysAgo: 20)
        try await save([show], [
            episode(show, daysAgo: 101),               // back catalog
            episode(show, daysAgo: 100),               // published as it was followed
            episode(show, daysAgo: 99),
            started, finished,
            episode(show, daysAgo: 10, isNew: false),  // seen
            episode(show, daysAgo: nil),               // no date
        ], in: store)
        try await store.saveProgress(Progress(episodeID: started.id, position: 30, duration: 100))
        try await store.markPlayed(finished.id)

        #expect(try await counts(store) == [show.id: 3])
    }

    @Test func aShowFollowedJustNowCountsOnlyTheLastSevenDays() async throws {
        let store = try makeStore()
        let justFollowed = show(followedDaysAgo: 0)
        let nothingNew = show(followedDaysAgo: 0)
        try await save([justFollowed, nothingNew], [
            episode(justFollowed, daysAgo: 1), episode(justFollowed, daysAgo: 6), episode(justFollowed, daysAgo: 8),
            episode(nothingNew, daysAgo: 400),
        ], in: store)

        #expect(try await counts(store) == [justFollowed.id: 2])
    }

    @Test func countsLeaveOutShowsKeptOnlyForTheQueue() async throws {
        let store = try makeStore()
        let show = show()
        try await save([show], [episode(show, daysAgo: 1)], in: store)
        let retained = try await retainEpisode(in: store, published: now)
        try await store.pool.write { db in
            try db.execute(sql: "UPDATE episodes SET isNew = 1 WHERE id = ?", arguments: [retained.uuidString])
        }

        #expect(try await counts(store) == [show.id: 1])
    }

    // MARK: - What a saved position runs again

    @Test func aSavedPositionReadsOnlyTheRowsOnScreen() async throws {
        let store = try makeStore()
        let show = show()
        let playing = episode(show, daysAgo: 1)
        try await save([show], [playing, episode(show, daysAgo: 2)], in: store)
        let counted = Counter(), listed = Counter()
        let now = now
        let observers = [
            Task { for try await _ in store.observeNewEpisodeCounts(now: { counted.add(); return now }) {} },
            Task { for try await _ in store.observeRecentEpisodeIDs(matching: "") { listed.add() } },
        ]
        defer { observers.forEach { $0.cancel() } }
        var rows = store.observeEpisodes(ids: [playing.id]).makeAsyncIterator()
        #expect(try #require(try await rows.next())[0].progress == nil)
        while counted.value == 0 || listed.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let countsBefore = counted.value

        for position in stride(from: 5.0, through: 50, by: 5) {
            try await store.saveProgress(Progress(episodeID: playing.id, position: position, duration: 100))
        }
        var position: TimeInterval?
        while position != 50 { position = try #require(try await rows.next())[0].progress?.position }
        try await Task.sleep(for: .milliseconds(100))

        #expect(counted.value == countsBefore)
        #expect(listed.value == 1)
    }

    @Test func aSavedPositionReachesItsShowsPageWithoutReadingTheEpisodesAgain() async throws {
        let store = try makeStore()
        let shown = show(), other = show()
        let playing = episode(shown, daysAgo: 1), elsewhere = episode(other, daysAgo: 1)
        try await save([shown, other], [playing, elsewhere], in: store)
        var page = store.observeEpisodes(podcastID: shown.id).makeAsyncIterator()
        #expect(try #require(try await page.next()).map(\.progress) == [nil])

        // Another show's position changes nothing on this page.
        try await store.saveProgress(Progress(episodeID: elsewhere.id, position: 5, duration: 100))
        try await store.saveProgress(Progress(episodeID: playing.id, position: 7, duration: 100))
        #expect(try #require(try await page.next()).map { $0.progress?.position } == [7])

        let readsAgain = try await store.pool.read { db in
            let episodes = try Store.episodesRequest(podcastID: shown.id).databaseRegion(db)
            return [episodes.isModified(byEventsOfKind: .update(tableName: "progress", columnNames: ["position"])),
                    episodes.isModified(byEventsOfKind: .insert(tableName: "episodes"))]
        }
        #expect(readsAgain == [false, true])
    }

    @Test func aNewEpisodeReachesTheCountsAndTheList() async throws {
        let store = try makeStore()
        let show = show()
        let old = episode(show, daysAgo: 5)
        try await save([show], [old], in: store)
        let now = now
        var countsIterator = store.observeNewEpisodeCounts(now: { now }).makeAsyncIterator()
        var idsIterator = store.observeRecentEpisodeIDs(matching: "").makeAsyncIterator()
        #expect(try await countsIterator.next() == [show.id: 1])
        #expect(try await idsIterator.next() == [old.id])

        let fresh = episode(show, daysAgo: 1)
        try await store.addLocalEpisode(fresh, to: show)

        #expect(try await countsIterator.next() == [show.id: 2])
        #expect(try await idsIterator.next() == [fresh.id, old.id])
    }

    @Test func theRecentListAndTheCountsUseTheirIndexes() async throws {
        let store = try makeStore()
        func plan(_ sql: String, _ arguments: StatementArguments) async throws -> String {
            try await store.pool.read { db in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
        let recent = try await plan(Store.recentEpisodeIDsSQL(searching: false), [100])
        let search = try await plan(Store.recentEpisodeIDsSQL(searching: true), ["a", "a", "a", 100])
        for list in [recent, search] {
            #expect(list.contains("USING COVERING INDEX episodes_published"))
            #expect(!list.contains("TEMP B-TREE"))
        }
        #expect(try await plan(Store.newEpisodeCountsSQL, [now])
            .contains("USING COVERING INDEX episodes_show_published (podcastID=? AND publishedDate>?)"))
    }

    // MARK: - Recent episodes and search

    @Test func recentEpisodesAreTheNewestOfFollowedShowsUpToTheLimit() async throws {
        let store = try makeStore()
        let one = show(), two = show()
        let undated = episode(one, daysAgo: nil)
        let third = episode(one, daysAgo: 3), first = episode(one, daysAgo: 1), second = episode(two, daysAgo: 2)
        try await save([one, two], [undated, third, first, second], in: store)
        let retained = try await retainEpisode(in: store, published: now)

        #expect(try await recent(store) == [first.id, second.id, third.id, undated.id])
        #expect(try await recent(store, limit: 2) == [first.id, second.id])
        #expect(try await recent(store, "kept").contains(retained) == false)
    }

    @Test func searchFindsEpisodeTitleShowTitleAndAuthorInAnyScriptAndCase() async throws {
        let store = try makeStore()
        let hebrew = show("סיפורים מהדרך", author: "Fixture")
        let french = show("Été à Paris", author: "ÉLODIE Fixture")
        let night = episode(hebrew, "לילה במדבר", daysAgo: 1)
        let school = episode(french, "L'ÉCOLE du soir", daysAgo: 2)
        let sale = episode(french, "100% off_air", daysAgo: 3)
        try await save([hebrew, french], [night, school, sale], in: store)

        #expect(try await recent(store, "במדבר") == [night.id])
        #expect(try await recent(store, "מהדרך") == [night.id])
        #expect(try await recent(store, "école") == [school.id])
        #expect(try await recent(store, "ÉTÉ") == [school.id, sale.id])
        #expect(try await recent(store, "élodie") == [school.id, sale.id])
        #expect(try await recent(store, "FIXTURE") == [night.id, school.id, sale.id])
        #expect(try await recent(store, "100%") == [sale.id])
        #expect(try await recent(store, "f_a") == [sale.id])
        #expect(try await recent(store, "%").count == 1)
        #expect(try await recent(store, "_").count == 1)
        #expect(try await recent(store, "missing").isEmpty)
    }

    // MARK: - Rows

    @Test func rowsKeepTheGivenOrderAndCarryTheirState() async throws {
        let store = try makeStore()
        let show = show()
        let one = episode(show, daysAgo: 1), two = episode(show, daysAgo: 2)
        try await save([show], [one, two], in: store)
        try await store.saveProgress(Progress(episodeID: two.id, position: 12, duration: 100))
        try await store.enqueue(two.id, at: 1)
        try await store.saveDownload(Download(episodeID: two.id, relativePath: "two.mp3", state: .done))

        var iterator = store.observeEpisodes(ids: [two.id, UUID(), one.id]).makeAsyncIterator()
        let rows = try #require(try await iterator.next())

        #expect(rows.map(\.id) == [two.id, one.id])
        #expect(rows[0].progress?.position == 12 && rows[0].isQueued && rows[0].downloadState == .done)
        #expect(rows[1].progress == nil && !rows[1].isQueued && rows[1].downloadState == nil)
    }

    @Test func downloadsAreTheGivenEpisodesOfFollowedShowsNewestFirst() async throws {
        let store = try makeStore()
        let show = show()
        let old = episode(show, daysAgo: 9), new = episode(show, daysAgo: 1), other = episode(show, daysAgo: 2)
        try await save([show], [old, new, other], in: store)
        let retained = try await retainEpisode(in: store, published: now)

        var iterator = store.observeLibraryEpisodes(among: [old.id, new.id, retained]).makeAsyncIterator()
        #expect(try await iterator.next()?.map(\.id) == [new.id, old.id])
    }

    @Test func aPlaylistFollowsItsRule() async throws {
        let store = try makeStore()
        let show = show()
        let one = episode(show, daysAgo: 1), two = episode(show, daysAgo: 2)
        try await save([show], [one, two], in: store)
        var unplayed = store.observeEpisodeIDs(matching: .unplayed).makeAsyncIterator()
        #expect(try await unplayed.next() == [one.id, two.id])

        try await store.markPlayed(one.id)

        #expect(try await unplayed.next() == [two.id])
    }
}

private nonisolated final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}
