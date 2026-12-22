# Handoff: Apple Podcasts import

Status as of 2026-12-03. Update this after each landed step and before any usage limit.

## 1. Done

| PR | What | Verified | Not verified |
|----|------|----------|--------------|
| #85 | Shortcut hand-off always answers on screen; lands in Library | Simulator | — |
| #87 | Shortcut sends id + name; Apple ids resolved in one batched lookup | Unit tests | Superseded by #93 |
| #90 | One import screen for every entry (Settings no longer swallows the hand-off); "Import Your Shows" with Close | Simulator, recorded | — |
| #91 | Shortcut read Feed URL / Name properties | Unit tests; runs on macOS | Superseded: on iOS 27 these properties come out empty |
| #92 | "Choose an Export File" offered when the shortcut brings nothing | CI | On the phone |
| #93 | Shortcut = Get Podcasts from Library → Combine Text (new lines) → URL Encode → Open `jimmy://import?text=…`; the hand-off is parsed one show per line (`Name by Author (apple link)` or a bare name) | Unit tests; a real library's output parses fully; a 42 KB hand-off works in the simulator | Broken on the phone: URL Encode got no input (fixed by #98) |
| #97 | This handoff note | — | — |
| #96 | Name fallbacks (`\| Premium`, `- Network`), leading "The", `&`/`+` in search; result screen stays up with "No Public Feed" and Add by Feed URL | Unit + app tests; simulator | On the phone (next build) |
| #98 | URL Encode's input is a text token (`WFTextTokenString`); a bare attachment came out empty on iOS 27 | Real iPhone: Found 87, Added 75, 12 not found | — |
| #103 | File or paste of a saved Podcasts list (new lines or a custom separator like `--//--`) read show by show, so name-only shows are searched and counted; Paste next to Add Shortcut | Unit + app tests; the real file parses to 73 links + 14 names; simulator paste | On the phone |
| #106 | Podcast Export history found anywhere in the file (sorted keys put the marker mid-file); followed shows without `feed_url` come in by Apple id or name | Unit tests; the real file gives 80 feeds + 4 names, 3,598 history entries | Import on the phone |

TestFlight build 202612021438 (commit 2a3398e) has #93 and #92, and is installed on Chen's iPhone.

Phone proof on that build, 2026-12-03 (iPhone Mirroring):
- Shortcut as shipped: Jimmy opens with "Nothing imported". In the Shortcuts editor, URL Encode's Text field is empty, so `text=` arrives blank.
- Same shortcut with URL Encode set to Combined Text (the #98 file, installed from iCloud Drive with no hand edits): iOS asks to send 87 podcasts to Jimmy, then Jimmy shows Found 87, Added 75 shows, 12 couldn't be found. This matches the simulator. The build then lands in the Library after a moment (#96 keeps the result up).
- Choose an Export File with the Get Podcasts from Library text file: Added 73 shows, with no not-found line. File mode reads only lines with an Apple link, so the 14 name-only shows are skipped without a word.
- Paste: this build has no paste control. The Paste button only shows when the build has no bundled shortcut.

Findings that shaped the fix:
- On macOS, "Get Podcasts from Library" returns 0 items even with a synced library. Use the Mac only to check that a shortcut runs; it can't show the action's output.
- On iOS 27, a Podcast item coerces to text as `Name by Author (https://podcasts.apple.com/…/id…?uo=4)`, wrapped in Unicode direction isolates. A show with no Apple Podcasts page comes through as just its name.
- Name-only shows are mostly shows removed from Apple's directory, paid tiers (Patreon, premium feeds) or Apple-only shows. Most can't be found by search, by design.

## 2. In flight

- **TestFlight builds**:
  - 202612030926: main 784b325, with #96 and #98.
  - 202612031146: main 0153df4, uploaded 2026-12-03 13:56 local. It has #96, #98, #99, #102, #103, #105 and #106: file import by name, Paste, Queue fixes, the Podcast Export real-file fix and the 7-day rule (#102).
  - These builds are out of date: `project.yml` is at 7.3.1. Test a current build instead (section 3).
  - As of 2026-12-03 neither was installed on Chen's iPhone or re-checked there. That needs Chen to lock the phone and leave the Mac idle: iPhone Mirroring and the Mac share the keyboard, so keep screen automation off while he's using it.

### Podcast Export (Mac) findings, 2026-12-03

- Built 0.1.0 from source (github.com/stanczykwyatt/podcast-export) after reading it: no network, no process launching; it copies `MTLibrary.sqlite` and its WAL to the export folder and opens only that copy.
- `podcast-export export <folder> --json` ran from the shell without any macOS prompt; no Full Disk Access or other security setting was changed.
- Output: `Podcasts.opml` (holds private feeds with tokens; never copy it anywhere shared), `Podcasts.md`, `Shows/`, `Listening History.csv`, `Listening History.json`.
- `Listening History.json` shape, keys sorted (fake values):

```json
{
  "episodes": [
    {"apple_podcasts_url": "https://podcasts.apple.com/podcast/id1000000001?i=1000000000001",
     "duration_seconds": 2880, "episode_number": 12, "finished": false, "guid": "fake-guid-1",
     "id": "EP-1", "last_played": "2026-04-29T22:01:00Z", "play_count": 1, "podcast_id": "SHOW-A",
     "position_seconds": 1296, "progress_percent": 45, "published": "2026-04-21T10:00:00Z",
     "saved": true, "saved_date": "2026-04-22T08:00:00Z", "season": 1, "show": "Made Up Show",
     "title": "A fake episode", "website": "https://example.com/ep1"}
  ],
  "format": "podcast-export history 1",
  "shows": [
    {"apple_id": 1000000001, "apple_podcasts_url": "https://podcasts.apple.com/podcast/id1000000001",
     "author": "Nobody Media", "episodes_played": 40, "feed_url": "https://feeds.example.com/show.xml",
     "following": true, "following_since": "2025-01-01T00:00:00Z", "id": "SHOW-A",
     "last_played": "2026-04-30T21:12:00Z", "private_feed": false, "seconds_listened": 119160,
     "title": "Made Up Show", "website": "https://example.com"}
  ]
}
```

- Optional keys: a field can be missing when it's empty (for example `feed_url` for private feeds, `last_played` for unplayed episodes).
- Counts in Chen's library (counts only): 131 shows (84 followed: 58 with `feed_url`, 22 with only `apple_id`, 4 with neither); 3,598 episodes, of which 3,119 are finished, 346 are in progress (position > 0, not finished), 673 have `last_played` and 19 are saved.

## 3. Next steps, in order

This is the launch-gate device test, [#109](https://github.com/chenkahana/Jimmy/issues/109). Simulator fixtures cover the shortcut hand-off, a pasted link and a Podcast Export import with made-up data (#204). They don't replace this run on the phone.

1. When Chen is away from the Mac with the phone locked: install the newest TestFlight build, version 7.3.1 or later, on the iPhone. Record its version and build number.
2. **Shortcut.** Delete the old "Move Podcasts to Jimmy", then in Jimmy go to Import Your Shows → Apple Podcasts → Add Shortcut. In the share sheet, Shortcuts is past Mail; scroll the app row with a scroll-wheel event, don't drag. Run it and allow sending.
   - Pass: Jimmy opens on the result screen and it stays up. The added shows plus the ones marked No Public Feed equal the Found number shown while it imports, and the added shows are in the Library.
3. **File import.** Choose an Export File with the saved Get Podcasts from Library text file.
   - Pass: shows with only a name are searched too, not skipped, and the result screen counts the ones not found.
4. **Paste.** Copy the text of that same file, then tap Paste next to Add Shortcut.
   - Pass: Jimmy reads the same shows as in step 3 and shows a result screen. Shows already in the Library are not added twice.
5. **Podcast Export history.** Put Podcast Export's `Listening History.json` in iCloud Drive and import it with Choose an Export File.
   - Pass: the played and in-progress counts in Jimmy match the file, and the Library and Unplayed look right.
6. Record the results. Library counts, show names and screenshots go only in a private test receipt, never in the repo, a PR or an issue. On #109, post the app version and build, plus pass or fail for each of steps 2 to 5. The gate passes when all four pass.
7. If a step fails, write the exact on-screen text and step in the private receipt, then fix on a branch off main with a PR that uses made-up data.
8. Separate from the gate: list the properties of Shortcuts' "Get Details of Podcast Episode" (names only). Read them in the editor on the phone: add the action to a temporary shortcut, tap its Detail field, then delete the shortcut.

## 4. Open PRs and issues that matter

- None open for this work; #96, #98, #99, #102, #103, #105 and #106 are merged.
- #40 and #57: older docs PRs, not part of this work.

## 5. How to resume

- Repo: `chenkahana/Jimmy` (public). Open PRs against `main`. Work in a worktree at `~/.worktrees/Jimmy/<branch>`.
- Generate the project first, since `Jimmy.xcodeproj` comes from XcodeGen: `make project`.
- Tests:
  - `swift test --package-path Packages/JimmyKit`
  - `xcodebuild -project Jimmy.xcodeproj -scheme Jimmy -destination 'platform=iOS Simulator,id=<iOS 27 simulator>' CODE_SIGNING_ALLOWED=NO test`
  - The app needs an iOS 27 simulator; `make test`'s default "iPhone 17 Pro" is iOS 26.5 here and won't run it.
- Shortcut: edit `Tools/shortcut/make_shortcut.py`, then run `Tools/shortcut/build.sh`, which writes and signs `Jimmy/Resources/Move Podcasts to Jimmy.shortcut` and needs macOS Shortcuts signed in to iCloud. To inspect a signed file: read the auth-data plist after the 12-byte AEA header, take `SigningCertificateChain[0]`'s public key, then `aea decrypt -sign-pub key.pem` and `aa extract`.
- Simulator hand-off:
  - From the command line: `xcrun simctl openurl <sim> "jimmy://import?text=<encoded>"`. iOS then asks "Open in Jimmy?", which has to be tapped.
  - A UI test can tap it through `springboard.buttons["Open"]`. Keep any such harness out of the repo.
- Device-only steps need Chen:
  - iPhone Mirroring connects only when his iPhone is locked and near the Mac; it may ask for Touch ID or his password. Without it there is no screen access.
  - `devicectl` can read the installed build: `xcrun devicectl device info apps --device <udid> --bundle-id com.chenkahana.Jimmy`.

## 6. Known traps

- A text parameter (URL Encode's Text, Open URL's URL) needs a `WFTextTokenString`; a bare `WFTextTokenAttachment` there shows as an empty field on the phone. Variable parameters (Combine Text's input) take the attachment.
- On the phone, open the shortcut in the editor: an empty grey field means it isn't wired.
- iPhone Mirroring turns a mouse drag into a tap. Scroll with a scroll-wheel event instead.
- A hand-built shortcut plist that decodes fine can still yield nothing on iOS. Copy the shape of a shortcut that works on the phone; property reads (`Feed URL`, `Store ID`) were empty there.
- Jimmy trims the hand-off text, so a shortcut that sends only tabs or newlines looks like "sent no shows".
- `make test` with the default simulator fails on this machine (iOS 26.5 is below the 27.0 deployment target).
- macOS privacy blocks reading `~/Library/Shortcuts`, `~/Documents` and iCloud Drive from the shell; Finder via AppleScript can copy files out.
- Clicking Allow on macOS automation prompts (for example "control Shortcuts") is Chen's decision.
- Personal data (podcast lists, feeds with tokens, screenshots) stays out of the repo and PRs; use made-up names in tests.
- Don't commit or push without being asked; open PRs, and Chen merges. Never add Claude attribution to commits or PRs.
