# Library and lists: #227, #234, #240

Working document for the launch readiness PR; deleted with the rest of `docs/plans` before review.

## #227 Library loads every episode, again and again

**Cause.** `LibraryView.startObservingEpisodesIfNeeded` (`LibraryView.swift:225`) observes
`Store.observeEpisodes(podcastID: nil)` (`Store+Episodes.swift:19`) from the first time Library appears until the app
quits, in every view mode. That query reads all episodes with their progress, so each saved position reads them again.
On a Mac, 500 shows with 200 episodes each: 1.8 s to open, about 1.3 s of CPU per saved position, 488 MB peak.
`BackgroundTaskManager.performRefresh` (`:136`, `:138`) loads all episodes twice for a log line.

**Design.** Each view mode gets its own query, which runs only while that mode is on screen (`.task`, so not under a
pushed page or another tab either).
- Shows: `observeNewEpisodeCounts()`, a `GROUP BY` with today's rule (unseen, published after the follow date or in the
  last seven days, whichever is further back). It reads no progress, so a saved position doesn't run it.
- Episodes: in two steps, so a saved position never repeats a search.
  `observeRecentEpisodeIDs(matching:limit:)` finds the newest 100 IDs and reads no progress;
  `observeEpisodes(ids:)` reads those 100 rows with progress, queue and download state.
- Downloads: `observeLibraryEpisodes(among:)` with the IDs `Downloads` knows. Search stays in memory: it's a short list.
- Search runs in SQL through a function on each connection that calls `localizedCaseInsensitiveContains`, as today.
  `LIKE` only folds ASCII case and would need escaping. 250 ms after the last keystroke. Same matches as now: episode
  title, show title or author.
- All of them use `removeDuplicates`.
- Migration `v34_episode_date_indexes`: `(publishedDate DESC)` lets the recent query stop at its 100th row instead of
  sorting the table (354 ms to 1 ms); `(podcastID, publishedDate DESC, isNew)` covers the counts (85 ms to 4 ms), which
  run again as each show refreshes.
- `observeEpisodes(podcastID:)` no longer accepts nil, so nothing can observe the whole library.
- The background refresh uses `episodeCount(matching: .recentlyAdded)`.

**Edge cases.** Retained Queue-only shows stay hidden. An empty library shows its empty page only once the shows have
loaded (`hasLoadedPodcasts`). "No results" names the search that ran, not the one still being typed. Old rows stay
until the new ones arrive. Episodes without a date sort last.

**Left alone, reported.** Suggestions and the assistant read all episodes when used; backup needs them all.

## #234 Clear Played can't be undone

**Cause.** `QueueView.clearPlayedEpisodes` (`:466`) removes the episodes one write at a time and never sets
`lastRemoval`. The single Undo puts an episode back at a number, which is off by one when the Queue has moved on.

**Design.** One path for both. `QueueRemoval` keeps the removed episodes and the Queue's order before. Clearing is one
write (`Store.dequeue([UUID])`), and so is Undo (`Store.restoreToQueue(_:order:)`): in the old order, each episode goes
after the nearest one above it that is still queued, else before the nearest one below it, else to the front.

**Edge cases.** Episodes added since stay after the old ones. The playing episode finished and left, or moved to the
front. An episode deleted meanwhile (unfollow) is skipped and the rest return. One added again by hand moves back to its
old place, as today. Leaving the Queue doesn't delete an episode, retained ones included. Nothing played: no bar.

## #240 Smart playlist rows are bare

**Cause.** `SmartPlaylistDetailView` (`:55`) draws its own title and date, from a list loaded once.

**Design.** Move Library's row (artwork, show, progress, swipes, menu, label) from `LibraryView.episodesList` to
`LibraryEpisodeRow`, and use it in both. The playlist observes its rule (`observeEpisodeIDs(matching:limit:)`, then
`observeEpisodes(ids:)`), so a row updates or leaves after Mark Played. The view model goes away with the one-off load.

## Tests

JimmyKit (`StoreLibraryListsTests`, `QueueRestoreTests`)
- Counts: the cases of `LibraryNewEpisodeCountTests`, moved to SQL; Queue-only shows don't count.
- A saved position doesn't emit counts or recent IDs; it does update the row.
- Recent: newest first, limit, no Queue-only shows; search by title, show and author, in Hebrew and accented Latin
  with other case, with `%` and `_` taken literally.
- The recent and count queries use their indexes (`EXPLAIN QUERY PLAN`).
- Downloads: only the given IDs, newest first, no Queue-only shows.
- A playlist's IDs change when an episode is marked played.
- Restore: unchanged Queue, new episodes at the end, first episode gone, moved episode, all cleared, deleted episode,
  retained Queue-only episode, first and last places.

App
- Clear Played and Undo through `AppModel`; the bar's text for one and for several.
- A hosted smart playlist shows the show's name and time left.

By hand: the three Library modes, search, a playlist, Clear Played with Undo; and the numbers above, after.
