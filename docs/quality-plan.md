# Jimmy quality plan

Goal (Chen, 2026-12-02): Jimmy should feel cutting edge and top of the line. Animations, performance, UX, stability, speed, comfort. This file is the phased plan; each step lands as a small PR, merges on green, and a TestFlight build follows so every change can be felt on a device.

Bar: simplicity, stability, accuracy. Amazing, not fine.

## Phase 0: CI you can trust

- Fix the flaky `DownloadsTests.reconcileDeletesADoneRecordWhoseFileIsGone` (three false failures on 2026-12-01). A red suite that cries wolf hides real regressions, and every later phase leans on CI.

## Phase 1: Apple Podcasts import, seamless

Approved 2026-12-02. Design: chenkahana/design, docs/jimmy-apple-podcasts-import.md.

- Import screen gains the Mac path: run the open-source Podcast Export tool on any Mac signed into the same Apple ID, share the OPML to Jimmy. Two lines of guidance, no new machinery.
- Accept Podcast Export's `Listening History.json` next to the OPML: played state and per-episode progress come across, matched with the existing `EpisodeMatcher` rules. Jimmy becomes the only independent app that carries Apple Podcasts progress without the multi-day privacy request.
- Device-check the existing "Move Podcasts to Jimmy" shortcut end to end (needs a real device; simulator has neither Podcasts nor Shortcuts).

## Phase 2: feel (craft rules audit, Jimmy)

From design/docs/craft-rules.md. Done already: rule 3 (panel flick, #72), rule 9 (dead swipe code removed, #73), rule 4 (chapter highlight radius, #74), rule 13 (glass toast layer, #75). Remaining, one PR each after a grep audit:

1. Rule 5: pressed state on touch-down (`isPressed`, scale 0.97 over 140ms) on custom buttons and rows.
2. Rule 6: springs for movement, ease-out for fades, velocity carried, two presets only.
3. Rule 7: every animation interruptible, state-driven, never timer-driven. Now Playing and panels first.
4. Rule 8: hit targets 44pt with 8pt gaps, grown with `contentShape`, starting at the mini player.
5. Rule 10: haptics at the commit moment via `sensoryFeedback` (skip, like, queue).
6. Rule 11: optimistic UI under 400ms for like, queue and follow, with rollback.
7. Rule 12: interactive keyboard and sheet dismissal.

Each PR: grep audit in the description, pure logic covered by unit tests, device checklist for Chen. Native feel always gets Chen's device check; CI only proves it compiles and logic holds.

## Phase 3: fast

1. Measure first: launch time (cold start signposts), list scroll (hitch time), memory (baseline footprint on a big library). Record the numbers in this file before touching code.
2. Fix what the numbers indict, one cause per PR. Common suspects to check: artwork decoding on the main thread, feed refresh on launch, GRDB queries on the main actor, image caching.

## Phase 4: stable playback

- Audit the playback path (AVPlayerEngine, AudioSessionController, interruption handling, Now Playing info, Watch session) against real-world stress: route changes (headphones, CarPlay), phone calls, backgrounding, long sessions. One fix per PR, logic tested where pure.

## Rhythm

- Small PRs, green CI, merge. TestFlight build after each phase step that changes feel, so Chen's phone always has the latest.
- Nothing ships to the App Store from this plan; TestFlight only, per Chen's standing rule.
