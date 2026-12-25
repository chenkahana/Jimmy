# Settings, links and release: #221, #229 (messages), #237, #239

Working document for the launch readiness PR; deleted with the rest of `docs/plans` before review.

## #221 The iCloud Sync switch does nothing

**Cause.** Nothing writes `jimmy.syncPayload`, and in Release `iCloudKeyValueStoreAvailable` (`AppDataDocument.swift:99`)
looks for an entitlement in Info.plist, so the observer never starts.

**Design.** Merge #241 (903dd90): the switch, `AppDataDocument.swift`, its start in `JimmyApp`, the README row and both
privacy copies. Then clear what it leaves: the comment in `AppModel.swift:88`, a blank line in `JimmyApp`, the unused
"Sync & Backup" string and the section name in `docs/design.md`.

**Existing users.** `iCloudSyncEnabled` stays in their preferences and nothing reads it. It was never in a backup.
The `ubiquity-kvstore-identifier` entitlement stays: removing it changes signing. Reported, not changed.

## #239 No privacy manifest

**Design.** Merge #243 (137d3a8), then check every line against the code, JimmyKit included:

| API | Where | Reason |
|---|---|---|
| UserDefaults | app and JimmyKit preferences; app group written by `SharedDataStore` | CA92.1, 1C8F.1 |
| UserDefaults | widget reads the app group (`WidgetData.swift:48`) | 1C8F.1 |
| UserDefaults | watch: only in JimmyKit code it doesn't call; the Release binary has no reference to it | none |
| Disk space | `FileStorage.swift:149`, refuses a write that doesn't fit | E174.1 |
| File timestamps, boot time | not used; only sizes are read, and `ContinuousClock` isn't on Apple's list | none |

The Release binaries decide, not only a source search: `nm` on each one for the listed symbols.
Collected data: the feedback form sends a name and one comment, so Name and Customer Support, linked, not tracking.
#243 also declared Other User Content for the same comment; dropped. XcodeGen bundles `.xcprivacy` files by itself, so
`project.yml` doesn't change. The CI step becomes three `cmp` lines.

## #237 Restore writes any setting in the file

**Cause.** `BackupService.importBackup` (`BackupService.swift:91`) loops over the file's keys and guesses types.

**Design.** One table, `BackupSettings.kinds`, key to kind (`flag`, `number(range)`, `choice(values)`, `text`), used by
export and restore. Restore walks the table, not the file. The file format stays as it is, so older versions can still
read new backups.
- Flags: `1`/`0` (what every version has written) and `true`/`false`; stored as a Bool.
- Numbers: finite and in range (speed 0.5 to 3, skips 1 to 300 seconds).
- Volume boost and appearance: known values only.
- Anything else is ignored and the current setting stays.

## #229 Following from a link says nothing

**Cause.** `DeepLinkRouter.navigate` (`DeepLinkRouter.swift:81`) uses `try?`. A link with no usable `url` parses to nil, and
`JimmyApp.handleURL` (`JimmyApp.swift:332`) then drops it, or follows with another `try?`.

**Design.**
- `LinkFollower` does the work and holds one outcome: followed, already following, or failed.
  `LinkFollowStatus`, on `AppShell`, shows it: toast for success, `subscriptionErrorAlert` with Try Again for a failure,
  and "Following show…" with a spinner once it has taken `SpinnerDelay.seconds`.
- The outcome waits while something covers the shell (onboarding on a first launch), so it isn't shown unseen.
  Settings and Now Playing are closed first, since the link leads to Library.
- "Already following" is checked before fetching (`FeedURLNormalizer.key`), so it works offline, and by ID afterwards,
  which covers a feed that has moved.
- `SubscriptionError.mapping` passes on a `LocalizedError`'s own text instead of matching words in it.
- `DeepLink.subscribe` carries an optional URL; nil means missing or not a web address, and gives its own message.
- `onOpenURL` moves above the launch-state switch. A link that arrives while the store couldn't open waits for Try Again.

**Kept.** A link follows without asking, as today. The two paths that followed (`jimmy://subscribe` and any other
`jimmy://` link with `?url=`) become one.

**Edge cases.** Same link tapped twice while loading: one request. `feed://` and `pcast://` addresses. Offline.

## Tests

- Backup: unknown keys ignored; each kind stored with its type; `1`, `0`, `true`, `false`; NaN, out of range, wrong type and
  unknown choices keep the current value; export then restore; a whole old-format backup file through `importBackup`.
- Links: parse with a good, missing, empty, non-web and `feed://` address; followed, already following without a request,
  server error, own error text, double tap, slow progress, retry.
- Manifests: Release build, `plutil -lint` and `nm` for the app, widget and watch app.
- By hand in a simulator: success, already following, error, bad link, cold launch, link over Settings.
