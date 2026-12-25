# Downloads: #223, #224, #236

Paths below are relative to `Packages/JimmyKit/Sources/JimmyKit/` unless they start with `Jimmy/`.

## Causes

- **#223** `AppModel.unsubscribe` (`Jimmy/App/AppModel+Library.swift:82`) only calls `Store.unsubscribe`
  (`Store/Store+Library.swift:78`). Deleting the episode row cascades to its `downloads` row, so nothing knows the
  file any more. A running task isn't cancelled either: it still moves its file into place, and saving its record then
  fails on the foreign key. `Downloads.reconcileAtLaunch` offers each file without a record to the store and ignores
  the refusal. Unfollow All, Reset All Data and the debug Delete All loop over `AppModel.unsubscribe`.
- **#224** `DownloadSessionDelegate` creates `Documents/Downloads` and nothing sets `isExcludedFromBackup`.
- **#236** `didCompleteWithError` calls `onFailed(episodeID)` without the error, and `Download` has no field for it.
  Also: `didFinishDownloadingTo` never looks at the HTTP status, so a 404 page is saved as `<id>.mp3` and shown as
  downloaded.

## Where imported audio lives

`LocalAudioImporter` writes to `Documents/ImportedAudio`; older importers used `ImportedAudio` or `SharedAudio`. None
used `Downloads`, so the whole Downloads folder can be left out of backups and imported audio stays in them. The v22
migration may have made a download record that points at an imported file, so unfollow must not trust a record's path.

## Design

**Unfollow.** `Store.unsubscribe` returns the IDs it deleted; episodes retained for the Queue aren't among them.
`AppModel.unsubscribe` passes them to `Downloads.removeDownloads(ofDeletedEpisodes:playing:)`, which waits for the
launch reconcile (before it there are no known tasks or records), cancels, forgets the record, and deletes the file
only when the record's path is exactly the one Jimmy writes, `Downloads/<ID>.mp3`.

- *Playing (or paused) from its file:* playback goes on, as it does today for a stream. Its file stays, because the
  player may open it again on a seek. The next launch cleans it up.
- *Finishing just after unfollow:* the delegate has moved the file but the main actor hasn't heard yet. `Downloads`
  remembers the removed IDs for the session and deletes such a file on arrival. A new `download(_:)` of the same
  episode, after following again, clears the mark.
- *App killed between the database write and the file delete:* the launch cleanup finds it.

**Launch cleanup.** After adopting files, look at files with no record. Delete one only if all of these hold:
- it is a regular file directly in `Downloads`, named exactly `<UPPERCASE UUID>.mp3`, with no record and no
  known running task;
- the download records loaded, and the store read every episode ID without an error;
- the library has at least one episode, and no show is still without episodes (a library reset, or an upgrade from the
  oldest builds, has shows whose episodes only come back with a refresh);
- none of those episode IDs is the file's.

Cost: after Unfollow All on an old version, the leftovers go at the first launch after a show is followed again.

**Backup.** One helper creates the folder and sets `isExcludedFromBackup`. `Downloads.init` calls it (new and existing
installs), and so does the delegate before each move, in case the folder was removed.

**Reason.** `DownloadFailure: String` with `noSpace`, `offline`, `notAvailable`, `other`; `Download.failure` is
optional, stored in a new nullable column `downloads.failureReason` (`v33_download_failure_reason`). An unknown stored
value reads as `other`. A new attempt and a success both save a record without a reason.
- `noSpace`: `ENOSPC`/`EDQUOT` or Cocoa's out-of-space error anywhere in the underlying errors, or
  `NSURLErrorCannotWriteToFile`, which is what URLSession reports for a full disk.
- `offline`: not connected, connection lost, data not allowed, roaming off, call active.
- `notAvailable`: HTTP 4xx except 408 and 429, or a URL or file that doesn't exist.
- `other`: everything else (timeouts, 5xx, 408, 429). A status outside 200..<300 never becomes a file.

Results that arrive before the launch reconcile now wait for it. Without that, a download that finished or failed while
the app was closed could be overwritten with "failed" and lose its reason.

**Screens.** Library > Downloads shows the reason in the failed row's second line, which is part of the row's VoiceOver
label. The show page's episode menu shows it under "Try Download Again". The episode page and Now Playing belong to the
playback group and keep their plain Download button.

## Tests

- Store: `unsubscribe` returns only the deleted IDs; retained ones keep their record. Leftover query: empty library,
  show without episodes, lowercase stored ID, normal case. Reason survives a save and load, is cleared by a later save,
  unknown value reads as `other`, upgrade from v32 keeps records.
- Downloads: removing a finished download deletes file and record; an in-flight one is cancelled and leaves no file,
  including when it finishes after removal; the playing file stays; a record pointing at `ImportedAudio` never deletes
  that file; unrelated downloads stay.
- Cleanup: removes only the exact names of missing episodes; keeps everything on a read error or an unsure library.
- Backup: `resourceValues` says excluded for a new and an existing folder, and not for `ImportedAudio`.
- Reason: error and status mapping, 404 leaves no file, retry clears it, a result that arrives before the launch
  reconcile keeps its reason, a later failure doesn't replace a known one.
- App: following, downloading and unfollowing through `AppModel` leaves no file; the messages.
