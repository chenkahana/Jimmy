# Discover recommendation boundary

The original page-only default remains unchanged. The separate, flagged
private draft is documented in “Private HPR4787 draft” below.

The recommendation adapter accepts only the versioned, reviewed
`DiscoverApprovedCatalog.json` resource from the signed Jimmy app bundle.
There is no such resource in this draft. Search, chart lookups and chart-based
topics use the existing services; none feed the episode adapter. The local
adapter sends no queries and reads no listening or imported-played data.

## Snapshot contract

The resource has `schemaVersion: 1`, an explicit `approved` decision, review
reference, approval time, expiry, scope, and episode rows. Each row needs a
canonical HTTPS publisher feed, an opaque case-sensitive publisher GUID, episode
source and host attribution, evidence for full episode / publication / language,
a playable HTTPS enclosure with a dated verification receipt, and distribution
rights and license links. It never converts a feed/GUID into a Store ID.

The common adapter ranks only eligible candidates and projects typed reasons
and renderable cards. Missing/expired approval, no eligible rows, offline,
missing opt-in, or unverified production playback can leave the shelf hidden.
Publisher episode and license links are explicit, and the recommendation
card uses app-owned decoration rather than loading third-party art. Charts
remain Popular shows, not a personalized or editorial fallback.

For the English TTS/open-source licensing pilot, at most one item is eligible
after explicit topic opt-in. No default feature, Hebrew substitution, or
history-derived opt-in. There is no production opt-in control or verified
Play adapter in this head, so production keeps both gates off.

## Approved pilot source, not bundled or enabled

- **Hacker Public Radio**, hosted by **Archer72**: [Is Piper TTS still open
  source in 2026?](https://hackerpublicradio.org/eps/hpr4787/index.html),
  Dec 8, 2026, 12:12, clean.
- [Canonical publisher MP3 RSS](https://hackerpublicradio.org/hpr_mp3_rss.php).
  Exact RSS GUID and exact unaltered enclosure are both
  `https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4787/hpr4787.mp3`.
- The episode source declares [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
  Carry host, publisher, episode source, and linked license together without
  publisher art, notes, transcript, or branding. The source owner checked
  audio response and decode; that is not Jimmy playback proof.

**Wired production interactions:** native Search, chart/topic navigation, and
explicit Follow through the existing show flow. The recommendation snapshot,
ranker, typed reason and card path are connected behind the gates. No recommendation
Play, Add to Queue, implicit Follow or composition with #141. The existing
`AppModel.play` moves an episode to the front of Queue; it is not a safe stand-in
for an unreconciled catalog item. Before bundling the item, confirm a native
Play route that uses the exact publisher enclosure and does not guess a Store ID
or mutate Queue implicitly, validate attribution and English opt-in on that
route, then approve the exact bundle revision and expiry.

## Private HPR4787 draft, based on page-only main

Ordinary Debug, Release and TestFlight builds do not define
`JIMMY_PRIVATE_HPR_PREVIEW`; there is no bundled snapshot in those builds,
even if a preview preference is copied onto the device. A coordinator can
opt a **separately distributed private build** in with Swift compilation
condition `JIMMY_PRIVATE_HPR_PREVIEW` (for example, a private override via
the untracked `Local.xcconfig`: `OTHER_SWIFT_FLAGS = $(inherited) -D JIMMY_PRIVATE_HPR_PREVIEW`).
Do not enable the flag in shared signing config, in public CI/Release, or in
the default distribution build. Standard unit tests fail if it is on; a private
test lane that sets it must also set `JIMMY_PRIVATE_HPR_PREVIEW_TESTS`. This flag is not a tester entitlement: the
coordinator must restrict distribution of the flagged archive to Chen.
Even in a flagged build, the English topic toggle defaults off; no ranking
uses history, and no outbound request follows from opting in or rendering.

### Dated verification

On Dec 13, 2026 (UTC), the HTTPS publisher episode page and MP3 RSS named
the same numbered episode, host Archer72 and publisher. The feed's
legacy Atom self-link uses HTTP, but the approved HTTPS path is the same
publisher host/path and is fetched over HTTPS. The RSS GUID is the exact
HTTPS publisher enclosure shown above; the episode page's MP3 link agrees.
The page's machine-readable license declares CC BY-SA 4.0. The full
unaltered HTTPS redirect download was 6,508,755 bytes, audio/mpeg, SHA-256
`1402094aa74bbb69225580fe4f1f449e1eab3adeb7e9f69549fea8d8140f1b61`.
FFmpeg decoded the full MP3 and its embedded title/artist/album match the
publisher's episode/host/show. The web page lists 12:12 but the downloaded
MP3 reports 13:33.36; the card does not assert a duration and the player uses
the actual asset. Receipt expires Dec 27 00:00 UTC; extending it requires
fresh review. None of these checks is native Jimmy audio proof.

### Playback and exact-head proof

The RSS enclosure remains the canonical publisher GUID and may rotate among
delivery providers. A Dec 13 full fetch through the publisher endpoint reached
[its DigitalOcean delivery object](https://hpr.nyc3.cdn.digitaloceanspaces.com/eps/hpr4787/hpr4787.mp3).
Direct HTTPS requests to that same object returned the pinned 6,508,755-byte
MP3 and exact digest, and its full decode matched. Explicit Play requests only
this exact object, rejects all redirects, and validates size and hash before
using the normal native player. Internet Archive and rotating mirrors are not
allowed as fallback routes. A verified copy is
kept in the app cache; a missing/corrupt cache, expiry, disabled build, or
disabled opt-in prevents preview restore. Relaunch with auto-restore enabled
rechecks the cached bytes and restores paused, with no network request and
no fallback into normal enqueueing Play. If cache was evicted, a fresh
explicit Play is required. An invalid endpoint or changed media hides the
candidate for that session; never substitute another source.

This is a player-only identity, not a Store episode. Preview Play, seek,
end of episode, next-track and auto-restore must not insert a subscription,
episode, progress row, or Queue row; Queue order must not change. The
source card offers linked publisher, episode and license credit and uses
app-owned artwork. There is no publisher artwork, notes or transcript.

Before distribution, record a flagged exact-head native run: verify a
normal build never exposes the pilot, flagged opt-in off/on/off and English
only, credit links, audible playback, persisted paused restore when enabled
with no outbound request, and the same followed IDs and Queue IDs/order
before Play, after Play, after relaunch and after the episode ends. Keep
the existing Search, topic/Popular Back, explicit Follow, and offline/stale
behavior. Standard CI covers default compile and regression tests; it is
not a substitute for the flagged build or native proof.
