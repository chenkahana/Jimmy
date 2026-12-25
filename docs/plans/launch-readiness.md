# Launch readiness: fix plan

Working document for this PR. It is deleted before the PR is ready for review.

Covers issues #220 to #240 from the pre-launch stress test. Issues that touch the same code are fixed together.
Every group goes through three steps, each with its own commit and a progress comment on the PR:

1. **Plan**: read the code, write the detailed design and the test list in `docs/plans/<group>.md`.
2. **Build**: make the change, smallest that fixes the cause.
3. **Test**: add regression tests, run the suites, check in the simulator where the change is visible.

## Groups

| Group | Issues | Main files | Runs |
|---|---|---|---|
| A. Feeds | #220, #222, #225, #226, #232, #233, and the "is this a feed" half of #229 | JimmyKit `Feed/`, `Import/FeedURLNormalizer`, `Store+Library`, `Info.plist` | wave 1 |
| B. Downloads | #223, #224, #236 | JimmyKit `Download/`, `AppModel+Downloads`, unfollow path | wave 1 |
| C. Playback | #228, #230, #235 | JimmyKit `Playback/`, mini player, episode page | wave 1 |
| D. Library and lists | #227, #234, #240 | `LibraryView`, `Store+Episodes`, `BackgroundTaskManager`, Queue, smart playlists | wave 2 |
| E. Settings, links, release | #221, #229 (messages), #237, #239 | Settings, `DeepLinkRouter`, `BackupService`, `project.yml` | wave 2 |
| F. Hebrew | #231 | `Localizable.xcstrings`, all views | wave 3 |

Groups in a wave don't share files, apart from adding migrations and changelog lines. F is last because the other
groups add text that needs translating.

## Existing work

Draft PRs #241 (#221), #242 (#220) and #243 (#239) hold untested fixes. Their commits are merged into this branch,
then reviewed and tested here. The PRs themselves are left alone. #244 (hiding duplicates that already exist) is a
follow-up with its own trade-offs and is not included.

## Design per issue

- **#220**: from #242. Store the GUID, match on (show, GUID) first, then audio URL. Keep the ID and listener state, update publisher fields.
- **#222**: try `https://` first for feeds, audio and artwork; allow plain `http` media only where iOS has a media-only exception; otherwise say the show needs a secure address.
- **#225**: when `itunes:new-feed-url` or a permanent redirect loads and parses, move the subscription to it, keeping show ID, queue and progress. Leave it alone if the new address is already followed.
- **#226**: save and send `Last-Modified`, skip an identical body before parsing, index `episodes(podcastID, audioURL)`.
- **#229**: reject documents without an RSS or Atom root; show success or the error when following from a link.
- **#232**: escape stray `&` and retry once; keep complete episodes from a cut-off feed without treating it as complete.
- **#233**: ignore dates more than a day ahead when working out a show's latest episode.
- **#223**: delete files of removed episodes when unfollowing; at launch, remove Jimmy's own download files that have no episode.
- **#224**: exclude the Downloads folder from backup, for new and existing installs.
- **#236**: save a reason (no space, offline, not available) and show it next to Try Again.
- **#228**: publish the load failure and show a message with Try Again, and Play Next when there is a queue.
- **#230**: on a media services reset, rebuild the session and player, reload at the saved position, paused.
- **#235**: use the live position when the page's episode is the one playing.
- **#227**: count new episodes in SQL, load the Episodes list in pages, search in the database, `COUNT(*)` in the background refresh.
- **#234**: Undo for Clear Played, restoring every place.
- **#240**: shared `EpisodeRow` with the Library list's actions.
- **#221**: from #241. Remove the switch and the claims.
- **#237**: restore only the exported keys, each with its own type.
- **#239**: from #243. A manifest per target; check it in a Release build.
- **#231**: extract every string, translate to Hebrew, plural rules for counts.
- **#238**: a repository setting, not code. An administrator has to turn it on.

## Final checks

Kit and app suites, Release build, an upgrade from a 7.3.2 database, the stress harness again (duplicates, broken
feeds, 100,000 episodes), a simulator tour in English and Hebrew, and an independent review of the whole diff.
Not possible here: a real iPhone, CarPlay, Watch, AirPods, or an App Store Connect upload.
