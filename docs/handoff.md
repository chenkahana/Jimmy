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
| #93 | Shortcut = Get Podcasts from Library → Combine Text (new lines) → URL Encode → Open `jimmy://import?text=…`; the hand-off is parsed one show per line (`Name by Author (apple link)` or a bare name) | Unit tests; a real library's output parses fully; a 42 KB hand-off works in the simulator; on a real iPhone, "Get Podcasts from Library" returns the shows in this shape | The full shortcut → Jimmy run on the phone |

TestFlight build 202612021438 (commit 2a3398e) has #93 and #92, and is installed on Chen's iPhone.

Findings that shaped the fix:
- On macOS, "Get Podcasts from Library" returns 0 items even with a synced library. Use the Mac only to check that a shortcut runs; it can't show the action's output.
- On iOS 27, a Podcast item coerces to text as `Name by Author (https://podcasts.apple.com/…/id…?uo=4)`, wrapped in Unicode direction isolates. A show with no Apple Podcasts page comes through as just its name.
- Name-only shows are mostly shows removed from Apple's directory, paid tiers (Patreon, premium feeds) or Apple-only shows. Most can't be found by search, by design.

## 2. In flight

- **#96 `fix/name-matching`** (CI running; Chen merges). Careful name fallbacks (`| Premium`, `- Network` only when the author is that network), leading "The" ignored, search terms encode `&` and `+`. The result screen stays up when shows weren't found, shows "No Public Feed", and offers Add by Feed URL.

## 3. Next steps, in order

1. When #96 is green, Chen merges it. Check what landed: `git fetch && git log --oneline origin/main -3`.
2. Wait for the TestFlight build from that merge (the TestFlight workflow runs on main): `gh run list --workflow TestFlight --limit 3`.
3. Phone proof (needs Chen; see section 5): delete the old "Move Podcasts to Jimmy", then in Jimmy go to Import Your Shows → Apple Podcasts → Add Shortcut, run it and allow Podcasts. Expect "Added N shows" with the unfound shows listed as No Public Feed. Open Library.
4. On the phone, also try "Choose an Export File" with an OPML, and pasting links.
5. If a step fails, note the exact on-screen text and step, then fix on a branch off main with a PR.

## 4. Open PRs and issues that matter

- #96: name matching and the honest result screen (above).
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

- A hand-built shortcut plist that decodes fine can still yield nothing on iOS. Copy the shape of a shortcut that works on the phone; property reads (`Feed URL`, `Store ID`) were empty there.
- Jimmy trims the hand-off text, so a shortcut that sends only tabs or newlines looks like "sent no shows".
- `make test` with the default simulator fails on this machine (iOS 26.5 is below the 27.0 deployment target).
- macOS privacy blocks reading `~/Library/Shortcuts`, `~/Documents` and iCloud Drive from the shell; Finder via AppleScript can copy files out.
- Clicking Allow on macOS automation prompts (for example "control Shortcuts") is Chen's decision.
- Personal data (podcast lists, feeds with tokens, screenshots) stays out of the repo and PRs; use made-up names in tests.
- Don't commit or push without being asked; open PRs, and Chen merges. Never add Claude attribution to commits or PRs.
