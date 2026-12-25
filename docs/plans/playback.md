# Playback fixes: #228, #230, #235

Working document for the launch readiness PR; deleted with the rest of `docs/plans` before review.

## #228 A failed Play says nothing

**Cause.** `Playback.handleItemFailed` (`Playback.swift:596`) only sets the private `itemFailed` and pauses.
`AVPlayerEngine.handleFailure` (`AVPlayerEngine.swift:222`) drops the item's error. An episode with no audio address is
as silent: `load` returns `false` (`Playback.swift:281`) and `play` returns at its first guard (`:304`).

**Design.**
- `PlaybackFailure` (episode ID, reason: offline, not available, other), published as `Playback.failure`.
- The engine reports a reason with the failure, read from the `NSURLError` in the item's error or in the
  failed-to-end notification's. Measured against a local server: 404 is -1100, 403 is -1102, 401 is -1013, 410 and 5xx
  are -1008. The error log stays empty for ordinary audio files and is deprecated in 27, so it isn't used.
- -1008 can't tell 410 from 500, so the "not available" message says "right now". A lost connection, a timeout or an
  unknown host is "other": it doesn't prove that the phone is offline.
- Published only when the listener was waiting for sound (`isPlaying`), and not while a newer load is on its way.
  Cleared by `play`, by any load that installs an episode, by `stop`, and when the message is closed.
- One alert (`PlaybackFailureAlert`): Try Again, Play Next, Cancel. `ToastCenter` is for success only by its own rule,
  and VoiceOver reads an alert once by itself. `AppShell` shows it over every tab. Now Playing is a separate UIKit
  presentation on top, so it shows its own while it is open and the shell's is off.
- Play Next takes the first later Queue entry with audio, the rule auto-play uses, starts it, and moves the failed
  episode to the end as Next does. Hidden when there is no such entry and for standalone previews.

**Kept.** Pause at the position, Play retries, auto-play passes entries with no audio (#206), an interruption ending
doesn't retry a failed item. A failure after a background auto-advance is one value, so one message on return.

## #230 A media services reset leaves a dead player

**Cause.** `AudioSessionController.observe` (`AudioSessionController.swift:53`) handles interruptions and route changes
only. After a reset the `AVPlayer`, its item and the audio tap are orphaned, and nothing marks the item as failed.

**Design.**
- Observe `mediaServicesWereResetNotification`: forget the session activation, then call
  `Playback.recoverFromMediaServicesReset()`. The next Play sets the category and activates again, as it always does.
- Recovery pauses and calls `engine.load` at the current position. `load` already makes a new `AVPlayer`, item,
  observers and tap, and reapplies speed, volume, boost, voice clarity and metering, so the engine needs no new method.
- Reloading at once, not at the next Play: a seek or late callback from the dead player could report position 0.
- `mediaServicesWereLost` isn't handled: nothing can be rebuilt until the reset that follows. An item failing with
  `AVError.mediaServicesWereReset` in between publishes no failure message.

**Edge cases.** Nothing loaded: no-op. Remote commands belong to the process and stay. Now Playing info is sent again
when `isPlaying` changes. A sleep timer keeps its end date or "end of episode", and the fade volume. A reset isn't an
end of episode, so it doesn't finish, advance or fire the timer. A successor still being looked up plays when it lands.

## #235 The episode page's progress stands still

**Cause.** `EpisodeDetailView.swift:96` and `:106` read `episodeWithState.playbackState`, a copy made when the page opened.

**Design.**
- `EpisodePageProgress`: the player's position and length when it holds this episode, otherwise the saved state.
- Two small views (the "3d · 38 min left" line and the bar) read it, so only they redraw each second.
- The page reads the saved progress again whenever its episode enters or leaves the player. `Playback` saves before it
  switches, so the value is current by then. An unsaved preview keeps the state it was opened with.
- Paused near the end shows "Played", as the lists do; while playing, the bar moves to the end.

## Tests

JimmyKit
- Reason from each error above, nested errors, no error, and a reset.
- `failure` is set for a failed Play with its reason, and for an episode with no audio.
- It isn't set for a paused item that fails, or when a newer load is pending.
- It clears on Play, on another load, on `stop` and when closed. A second failure replaces the first.
- A failure after auto-advance names the new episode.
- Real `AVPlayer` with a missing file publishes a failure; Play recovers and clears it.
- Reset: reloads once at the position, paused, with skip silence, speed and boost; a no-op with nothing loaded; keeps
  both kinds of sleep timer; doesn't finish or advance; a failed item recovers; a finished one stays finished.
- Real `AVPlayer`: a new item after a reset, and Play goes on from the position.

App
- A synthetic reset notification reaches a fake engine through `AudioSessionController`; a later "interruption ended"
  doesn't start playback.
- Play Next picks the first entry with audio, starts it and moves the failed one to the end.
- The alert is presented over a hosted view with the right buttons, with and without a next episode.
- `EpisodePageProgress` for current, not current, finished and replayed episodes; saved progress after a switch.

Not possible here: Reset Media Services on a real iPhone, and AirPods or CarPlay during one.
