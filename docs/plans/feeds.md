# Feeds: #220, #222, #225, #226, #232, #233 and the parser half of #229

Working document for this PR, removed before review. Paths are under `Packages/JimmyKit/Sources/JimmyKit` unless noted.

## Causes

- **#220** `Store+PreviewQueue.swift:80` matches a feed item by audio URL or an ID hashed from it. The branch already adds
  `episodes.feedGUID` (v32) and matches on it, but a row with no stored GUID whose URL changes before the first refresh after
  the upgrade is still duplicated, and `updatePublisherMetadata` writes every row on every refresh.
- **#222** No App Transport Security exception, and `FeedFetcher` asks for the `http://` address as written.
- **#225** `Store.apply` never touches `podcast.feedURL`. `itunes:new-feed-url` is only saved for sharing, 301/308 is ignored.
- **#226** `Store.apply` drops `lastModified`, `AppModel+Library.swift:138` never sends it, an identical body is parsed and
  applied again, and the audio URL lookup scans every episode of the show (no index), so it is quadratic.
- **#229** `FeedParser.parse` accepts any well-formed XML. **#232** One XML error discards every episode.
- **#233** `lastEpisodeDate` is an uncapped maximum, in `subscribe`, `apply` and the preview.

## Design

**Matching (#220).** The rules are the table at the top of `Store/Store+EpisodeMatching.swift`: GUID, audio address or ID,
then title plus exact date. Copies that 7.3.2 left behind are updated one at a time, not merged (#244). A GUID the publisher
reuses for another episode doesn't match (so a repost with new audio and a clearly later date is a new episode, as in 7.3.2), and a new GUID for the same audio replaces the old one if title or date also match.
Previews and restores use the same rules, so backups now carry GUIDs (`episodeGUIDs`, optional). Two items that
resolve to one row: the first wins, so they don't take turns rewriting it. Writes happen only where a value differs. IDs
don't change, so a download (`Downloads/<episode id>`), progress and queue place stay valid.

**Secure addresses (#222).** `SecureURL.upgraded(_:)` turns `http://host/...` into `https://`, leaving other ports alone.
`FeedFetcher` uses it for the request and for redirects. If the secure address can't be loaded, it throws
`insecureAddress` with a readable message; offline and timeouts stay what they are. The parser upgrades artwork.
Streaming
and downloads must call the helper too (lanes B and C). `NSAllowsArbitraryLoadsForMedia` was tried and left out: on the
iOS 27.2 simulator AVPlayer still refused a plain `http` MP3 with it (-1022), while the `https` address played.
`FeedURLNormalizer.key` treats http and https as one feed. IDs hashed from
the old key keep using the old key.

**Unchanged feeds (#226).** Migration v33 adds `feed_validators` (podcastID, feedURL, parserVersion, etag,
lastModified, fingerprint). `Store.feedRefreshRequests(for:)` sends validators, ETag included, only if the row was written for this address
by this `FeedParser.version`. So a 7.3.2 database has none and does one full refresh (GUID backfill), and raising the
version makes every feed parse again. Same hash: no parsing, only changed validators are saved. `lastFetched` is only a
fallback for refresh order, which uses the attempt recorded at dispatch, so a 304 doesn't write it. New index
`episodes(podcastID, audioURL)`. The podcast row is written only when something in it changed.

**Moves (#225).** The fetcher reports the address reached by an unbroken run of 301/308 at the start of the redirects;
validators are not forwarded across such a hop, so the new address answers in full. The refresher follows
`itunes:new-feed-url` (at most 5 steps) after a normal answer, and the saved one when the old address answers "not
changed" (once a day) or fails (at once). A move needs a complete, parsed feed. No move for: the same address, a loop, an address another show
has, a temporary redirect. `apply` switches `feedURL` in the same transaction as the episodes and remembers the old
address in `former_feed_addresses`. `podcastForFeed` looks there, and at the ID derived from the address, so following the
old or the new address finds the moved show. Restoring a backup maps shows by address the same way.
When the current address fails, up to three former ones are read, and the show moves back to the first that has a complete
feed that has one of the show's stored GUIDs or audio addresses, because the old domain can belong to someone else by now.
The address it left is marked as failed: redirects to it (query ignored, for signed addresses) are read through without
moving again. It is tried once a day, with the same check, and the show goes back when it works. Discover and show pages compare with every
address a followed show has or had. Not done: a show can't move to an address that only a queue-only source has, because that
means merging two shows' episodes and queue entries.

**Broken feeds (#229, #232).** Root must be `rss`, `rdf:RDF` or `feed`, else `FeedError.notAFeed`. On an XML error, escape
stray `&` (outside CDATA, comments, declarations; valid references kept) and parse once more. If that also fails, return
the complete episodes marked `isPartial`, or throw if there are none. A partial result stores no validators and doesn't
overwrite sharing links or cause a move.

**Future dates (#233).** `ParsedFeed.latestEpisodeDate` and the SQL maximum ignore dates more than a day ahead. v33
corrects stored rows. A refresh with no changes also moves the date forward, for an episode whose date has now arrived.

## Edge cases

Old address dead but the new one saved earlier; new address answers with a web page; new address already followed or only
queued from; A to B to A; https that redirects to http; `http` on a custom port; server that changes its ETag every time;
publisher drops the enclosure for a while; two items with one title and date.

## Tests

- Store: GUID match for token, host, title (exists); NULL GUID plus URL change; ambiguous title/date not merged; unchanged
  apply writes nothing; downloaded file still found; move keeps ID, queue, progress; old and new address find the show;
  collision leaves it alone; restore after a move; future dates in subscribe, apply, migration, and when the day comes.
- Migration: a database stopped at v31 (7.3.2) with rows, then opened.
- Network (stub): conditional headers, https upgrade, insecure error, 301/308 against 302, announced move, loop, dead old
  address, page instead of a feed, same body skipped, parser version.
- Parser: roots, stray `&` in text, attribute and CDATA, cut-off feed, nothing complete.
- App: `refreshAll` sends `If-Modified-Since`; following a moved show's old address returns it.
- Not committed: timing of 100 feeds with 200 episodes, before and after.
