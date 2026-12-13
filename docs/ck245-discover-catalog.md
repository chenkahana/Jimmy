# Discover recommendation boundary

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
