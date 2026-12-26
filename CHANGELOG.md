# Changelog

All notable changes to Jimmy are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [7.4.1] - 2026-12-26

### Fixed

- Episodes that earlier versions added twice when their audio address changed appear once after the next refresh. The one you played, queued, downloaded, starred or bookmarked stays. If you used both, both stay.

## [7.4.0] - 2026-12-26

### Added

- iCloud Sync, in Settings, keeps the shows you follow, your Queue, played marks and your place in each episode the same on all your devices. It's off until you turn it on.

### Changed

- Opening Jimmy no longer moves the last episode to the front of the Queue.

### Fixed

- The whole app is in Hebrew on a Hebrew iPhone: every screen, message and count, plus widgets, the watch app, Siri phrases and CarPlay. Before, most of it was in English.
- A long episode title that scrolls starts at its beginning in the Queue, the mini player and Now Playing, also when it's Hebrew in an English app or English in a Hebrew one.
- Unfollowing a show deletes its downloaded files too.
- Downloaded episodes no longer take up space in iCloud and device backups. Imported audio is still backed up.
- A failed download says why: no space, no connection, or a file that isn't available.
- A missing file's error page is no longer saved as if it were the episode.
- When an episode can't play, Jimmy says why: you're offline, the audio isn't available, or something else went wrong. The message has Try Again, and Play Next when the Queue has another episode.
- After a refresh changes an episode's audio address, Try Again and Play use the new one and keep your place.
- If iOS doesn't let Jimmy start audio, Jimmy says it couldn't play instead of doing nothing.
- A message about an episode that can't play no longer closes Settings or another open sheet. It appears once you close it.
- If iOS restarts its audio service, the episode stays at its position and Play works again without reopening Jimmy.
- The progress bar and time left on an episode's page move while that episode plays.
- A link that follows a show says what happened: the show is followed, you already follow it, or why it couldn't be. If it takes a moment, Jimmy says it's working on it.
- Restoring a backup no longer adds an episode again if its audio address has changed since.
- Restoring a backup only changes the settings a backup holds, and skips a value it can't use.
- When a publisher changes an episode's audio address, Jimmy updates the episode instead of adding it again. Your place, played mark, download and Queue position stay.
- Import Show List (JSON) no longer opens the file picker again while it imports.
- Corrected episode titles and notes arrive with the next refresh.
- Shows, artwork and audio with an old `http://` address load over a secure connection. If a show has no secure address, Jimmy says so.
- A show that moves to a new feed address keeps updating there, and goes back to the old address if the new one stops working.
- A feed that hasn't changed is no longer read again on every refresh.
- A show still loads when a title in its feed contains something like an unclosed tag, such as `Tom & Jerry <Show>`.
- A web page can no longer be followed as a show.
- One stray character or a cut-off download no longer hides a whole show.
- An episode dated far in the future no longer keeps its show first in Library.
- Library opens quickly and stays light during playback, however many episodes your shows have. It no longer reads every episode each time your position is saved.
- Clear Played in the Queue shows Undo, which puts every episode back in its place. Undo also stays when the Queue is empty.
- Smart playlists show artwork, the show's name and your progress, with the same swipes and menu as Library. The list updates as you listen.

## [7.3.2] - 2026-12-22

### Added

- Settings has a Sharing section with a preferred source: Apple Podcasts, Spotify, or RSS / Publisher Site (the default). Show pages, episode menus and Episode Detail have Share and Copy Link, which send one web link from that source. If the source has no link, Jimmy says why and offers the other links it knows. Spotify needs a link you add yourself, unless the feed names one.

### Fixed

- On a show page, the Episodes heading scrolls away with the list instead of stopping on top of the clock.
- Sharing an episode no longer sends its audio file address, and Copy Link no longer copies an Apple Podcasts search page.
- An episode whose stream fails to load or breaks off no longer shows as playing in silence. It pauses where it was, and Play tries it again.
- When a streamed episode ends with the phone locked, Jimmy asks iOS for a little background time to start the next one in the Queue.
- Queue auto-play goes past entries that have no playable audio instead of stopping there.
- Closing Now Playing moves one cover steadily down into the mini player, following your finger, without a jump.
- Asking the assistant for "the latest episode of" a show finds the show.
- Importing a shared Opus file that iOS can't read now explains why.

## [7.3.1] - 2026-12-19

### Changed

- New App Store screenshots. The app is the same as 7.3.

## [7.3] - 2026-12-18

### Added

- Settings has a Volume Boost control (Off, Normal, High) that levels quiet and loud episodes toward -16 LUFS (High: -14, with light compression), with a limiter so it can't clip. It starts Off. It does not apply to HLS streams or on Apple Watch.
- Settings has a Voice Clarity switch: a light EQ that trims rumble below 80 Hz and lifts the speech band around 3 kHz by 2.5 dB. It starts off, and does not apply to HLS streams or on Apple Watch.
- Settings has a Skip Silence switch that jumps over long pauses in downloaded episodes. Jimmy analyzes an episode the first time you play it from a download. It starts off.

### Changed

- The Queue shows its episodes as cards on a background lit by the current cover, with the episode count and time left above them. A held card lifts and follows the finger up and down, and the cards around it spring out of its way.
- The mini player and Now Playing share a rim of light from the cover. Opening Now Playing settles the cover from a slight tilt, the artwork stays still while the light moves with the speech, and the transport buttons give a little when pressed.
- On the open iPhone Duo, Now Playing sizes the artwork to the screen and centers it beside a full-width column of controls, and a show page shows its whole cover beside the title, Follow and description, with the first episodes on screen. Both follow the screen live as the Duo folds.
- In dark mode, Now Playing dims the color it takes from the artwork so the screen stays dark.
- Jimmy stays in portrait on the folded iPhone Duo and on other iPhones; the open Duo still rotates.
- Now Playing is quieter around the cover: in dark mode the cover's color lights the area around it and fades to black behind the controls, the title is bolder than the show, the show name opens the show, and Play, Pause and the skips are plain glyphs instead of a blue circle in a gray capsule. On the open iPhone Duo the controls get more room beside the cover.
- The launch screen's status bar follows the system appearance instead of always using dark text.
- Show artwork in Discover and on an episode page is plain artwork, like Library's: no painted glass edge, and no drop shadow, which was invisible in dark mode anyway.
- The local audio import sheet uses the sheet's own background instead of drawing a second card inside it.
- Library no longer adds a fixed tab-bar-height gap under its content; the system already keeps it clear of the tab bar and mini player.
- Dragging an episode in the Queue lifts it under your finger, tilts it with your hand, makes room for it as you move, and settles it into place when you let go. Holding near the top or bottom scrolls the queue. A hold that doesn't move still opens the menu.
- Episode rows look the same on a show page, in the Queue and in Library's Episodes: each shows its own cover (or the show's), and titles wrap instead of cutting off. On a show page a row adds a short description and a More menu with Play, Play Next, Add to Queue, Played, Download and Share. The Queue marks the episode in the player under Now Playing, with the rest under Up Next, and Remove from Queue now has to be tapped rather than full-swiped.
- A show opened from Search or Discover that you don't follow offers Play on its episodes, not Add to Queue: those episodes aren't saved until you follow the show, so queueing one didn't stick.

- Copying an episode's Apple Podcasts link and adding a podcast by URL now say so with a quiet message at the bottom instead of a pop-up you have to dismiss. Errors still use an alert.
- Sped-up speech sounds cleaner: above 1x, playback uses Apple's higher-quality pitch correction. The Watch and Low Power Mode keep the lighter one to save battery.

### Fixed

- The mini player shows the cover of an episode kept only in the Queue, from its own stored show, instead of a blank square. It also no longer stays blank, or stuck on the show's cover, when the episode's cover finishes loading after the player appears.
- A Queue cover whose episode and show artwork both failed to load comes back on its own once either loads again, without scrolling the row away and back. Jimmy asks again 15 seconds after a failure, then less often, up to every 4 minutes, while the row is on screen.
- The Queue's swipe buttons (Play Next, Mark Played, Download, Remove from Queue) work again; hold-to-drag reordering had been swallowing their taps.
- Library's Episodes and Downloads lists swipe: Play Next and Add to Queue from the leading edge, Mark Played and Download from the trailing edge, and Cancel or Remove Download on a download. A sideways swipe no longer opens the episode. A full swipe on a download never deletes it.
- Play Next puts an episode right after the one in the player, wherever that sits in the queue, and first when nothing from the queue is in the player. It used to always put it second.
- Dragging a Now Playing panel (speed, sleep, chapters) down closes only the panel, not Now Playing, including when Now Playing opens as a sheet (Reduce Motion, iPad).
- Now Playing and the mini player show the show's cover when an episode's own cover doesn't load, instead of an empty square.
- Now Playing's Close button is no longer covered by the artwork's glow.
- Image fades run at their intended 0.2 s on 120 Hz screens; they ran at half length there.
- CarPlay: Jimmy now registers its CarPlay scene the way an audio app must, which was the likely cause of the crash on launch, and Now Playing is no longer a tab. CarPlay shows two tabs, Queue and Library (tap a show for its episodes); tapping an episode plays it and opens the system Now Playing screen. Lists stay within what the car can show, and a quick double tap, a tab switch or a disconnect while a list loads no longer pushes a stray screen. Connecting doesn't start playback on its own. Not yet checked on a CarPlay screen.
- New episodes now arrive without opening Jimmy: background refresh actually runs again. Jimmy registers its background refresh and processing tasks with the Background fetch mode iOS requires, schedules them when you leave the app instead of cancelling them, and asks for the most frequent cadence iOS allows, reusing the same refresh as a pull to refresh.
- Now Playing's speed, sleep and chapters panel follows your finger from the first point, closes on a quick flick even when short, and keeps sliding away from where you let go instead of jumping back first.
- The current chapter's highlight in the chapters panel has corners that follow the panel's curve.
- A queue row is one VoiceOver stop, with Play/Pause as a custom action, instead of two (the row, then its own Play button again); Now Playing's More button is one stop instead of two (one named, one silent).
- Watch: queue rows are buttons VoiceOver can activate, skip buttons have names, and "Nothing Is Playing" matches the phone.
- Library's first load no longer replaces the page with a spinner.
- The feedback form closes when sending completes instead of on a 1.5-second timer.
- The mini player tip's title is in title case, like other titles.
- Onboarding's import button sits on a bar, so the source list no longer shows through behind it.
- The running sleep timer's Cancel button fits on one line.
- At the largest text sizes the mini player drops Skip Forward and stops its text at the first accessibility size, so the episode title is readable instead of "K…".
- An episode shows the same length and date everywhere: Library, podcast pages and episode detail use the queue's "42 min" and "Today", "3d" or "Oct 2".
- Search keeps the last Top Shows it loaded, on this device, and shows them with a Try Again row when a fetch fails, instead of an error page.
- Show notes keep their paragraphs, line breaks and list items, and linked text links to its page instead of running together as plain text.
- Launch no longer flashes "Queue Is Empty" before the queue appears.
- Now Playing follows your finger as you drag it down, and a quick flick down closes it.
- A queue row's Play button takes taps across a 44-point target; it was 33 points.
- Now Playing's Close, More, Speed, Sleep and Chapters controls take taps across a 44-point target; Close was 18 × 10 points.
- Artwork that's already loaded shows at once when a screen opens, so a podcast page no longer starts with a blank hero that fades in.
- The mini player's Play and Skip Forward buttons take taps across a full 44-point target instead of just the glyph.
- Download buttons on Now Playing, episode detail, and episode rows now download the episode.

### Removed

- About 4,000 lines of code nothing used: unused views (status badges, error banners, skeleton loaders, cards and buttons), services, view models, protocols and helpers.
- Firebase analytics and crash reporting SDK.
- Four legacy CI workflows and their supporting scripts; replaced with one minimal workflow.

### Added

- Settings has a Volume Boost control (Off, Normal, High) that levels quiet and loud episodes toward -16 LUFS (High: -14, with light compression), with a limiter so it can't clip. It starts Off. It does not apply to HLS streams or on Apple Watch.

### Changed

- Swipe actions use system colors (indigo Play Next, blue Add to Queue, green Mark Played, orange Download) so a revealed action no longer reads as disabled; docs/design.md lists them as the exception to the one-accent rule.
- While you scrub, Now Playing's elapsed and remaining times grow and go full strength.
- Playback speed is a slider from 0.5× to 3× in 0.05× steps with a readout and 0.75×–2× presets; each step ticks.
- Jimmy reopens on the tab you last used instead of always on Queue.
- Suggestions shows placeholder rows while it ranks, instead of a lone spinner, and has a Done button.
- Now Playing's More menu adds Go to Episode and Go to Show, and the Chapters button only appears when the episode has chapters.
- One name per action: Follow and Unfollow everywhere (Library, Search, Settings' Unfollow All Shows), Send Feedback in both places, and in-progress text ends with a real ellipsis.
- Now Playing's skip buttons bounce and tick when tapped, a speed change ticks, and setting a sleep timer gives a success tap.
- Marking an episode played is called Mark Played (and Mark Unplayed) in every swipe and menu, and Add to Queue uses one icon everywhere.
- Opening Now Playing zooms in from the mini player's artwork instead of sliding up as an unrelated screen; it still follows your finger down and closes on a flick.
- Now Playing sits on a flat color sampled from the artwork, with transport in one glass capsule. Speed, Sleep and
  Chapters open one bottom panel, and chapters show their lengths. Download moves to the More menu.
- Tabs are Queue, Library and Search. The mini player sits above the tab bar, which shrinks as you scroll, and
  Settings, Add by URL, Listening Stats and Feedback open from Library's More menu.
- Library: shows are an artwork grid with no cards, search is the system search field, the Shows/Episodes switch
  sits under the title, and unsubscribing moves to each show's context menu. A show counts its new episodes.
- A calmer look: system backgrounds instead of the gradient backdrop, no card shadows, plain section headers,
  standard empty states, and a new accent color.
- Settings is a native grouped form: Playback, Appearance, Sync & Backup, Import & Export, About, with
  destructive actions last and the app version shown once.
- Discover is a plain list: your recent searches, then Top Shows as a numbered ranking. Search results are rows,
  and loading shows placeholder rows instead of shimmering cards. The Featured and Trending Episodes rows, which
  repeated the same chart, are gone.
- The queue is a plain list with artwork rows, drag to reorder, and swipe or long-press for Play Next, Played, Download and Remove.
- Podcast pages open on the show's artwork as a large hero that fades into the page; episodes are plain rows and
  show notes are set in New York.
- Simplified architecture with a new core package, JimmyKit.
- Xcode project now generated from `project.yml` via XcodeGen; build with `make build`.

### Added

- Siri and Shortcuts: "Play my queue", "Play the next episode", "Skip forward" and "Skip back" in Jimmy. They play in the background, through the same queue as the app.
- Home Screen and Lock Screen widgets show what's playing and what's next in the queue; a Control Center control plays or pauses the queue.
- Next Track on the Lock Screen, AirPods and CarPlay plays the next queued episode; the one you skipped keeps its place in the episode and moves to the end of the queue. The Lock Screen also offers playback speeds and shows the current chapter when an episode has chapters.
- Library has a Downloads segment: episodes downloading (with progress), ones that couldn't download (Try Again), the ones on this iPhone, and the space they take. Swipe or touch and hold to remove a download.
- Removing an episode from the queue shows Undo for five seconds, which puts it back in its place; Clear All asks first.
- VoiceOver announces when a download finishes or fails and when the sleep timer ends.
- Single CI workflow for build validation.
- Community files: LICENSE, CONTRIBUTING.md, CODE_OF_CONDUCT.md, SECURITY.md, SUPPORT.md, THIRD_PARTY_NOTICES.md, documentation.
- A real Apple Watch app (Now Playing, Queue, Recent) that controls the phone's player over
  WatchConnectivity. Standalone playback with downloads to the watch is planned for later.
- Release guide in `docs/release.md`.
