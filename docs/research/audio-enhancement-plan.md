# Audio enhancement plan: loudness, pitch quality, skip silence

Status: proposal, written against `main` as of 2026-11-27. Phases 1 through 4 below have since shipped; each
phase now says so and links to the code and tests.

## Why

Side by side with Apple Podcasts on stock settings, on every show and at normal speed, Jimmy sounds worse.
Jimmy already uses the same engine (`AVPlayer`, session `.playback` / `.spokenAudio`), so decode quality is
not the gap. The gap is processing: Jimmy plays the raw file.

What the code does today (`Packages/JimmyKit/Sources/JimmyKit/Playback/AVPlayerEngine.swift`):

- `AVPlayer(playerItem: AVPlayerItem(url:))`, with `rate` and `defaultRate` kept in sync.
- `volume` is `AVPlayer.volume` only. It is 0...1 and cannot amplify. It exists for the sleep-timer fade.
- `audioTimePitchAlgorithm` is set via `PlaybackQuality.pitchAlgorithm(rate:cheapProcessing:)`
  (`PlaybackQuality.swift:11-23`): `.spectral` above 1.0x, `.timeDomain` as the cheaper fallback on watchOS and
  in Low Power Mode. (Phase 1, shipped.)
- Volume Boost and Voice Clarity attach a loudness tap (gain, compressor, limiter, and a Voice Clarity EQ) via
  `AVMutableAudioMix` (`AVPlayerEngine.swift:268-298`, `LoudnessTap.swift`, `LoudnessProcessor.swift`,
  `LoudnessFollower.swift`), with Volume Boost (Off/Normal/High), Voice Clarity and Skip Silence toggles in
  `SettingsView.swift`. Skip Silence analyzes downloaded episodes for silence ranges and skips them during
  playback (`AppModel+Playback.swift:52-69`, `Playback.swift:520-534`). (Phases 2, 3 and 4, shipped — see each
  phase below.)

Quiet or uneven shows stay quiet and uneven. Apple Podcasts levels them. That is the most likely reason
Jimmy "sounds worse" on every show. This is an inference from the code and the symptom, not a measurement.
Step 0 below confirms it.

## Step 0: measure first (half a day)

Pick 5 to 8 episodes across shows (loud, quiet, music-heavy, two-host, solo). For each, play in Jimmy and in
Apple Podcasts at the same device volume and record the output of both apps. Offline analysis of the source
file only establishes the source baseline — it cannot tell whether playback processing explains the
difference, since both apps would analyze the same unprocessed file.

- Measure integrated loudness (LUFS) and true peak per episode, for example with `ffmpeg -af ebur128=peak=true`.
- Write the numbers into `docs/research/audio-loudness-baseline.md`.
- Pass criterion for the project: Jimmy episodes land within about 1 LU of the target on all samples, for
  episodes whose measured loudness is within the Phase 2 gain cap (+12 dB) of the target — a -30 LUFS episode,
  for example, needs 14 dB of gain to reach -16 LUFS and can only be brought to -18 LUFS, so it is out of range
  for this criterion. Track out-of-range episodes separately; closing that gap (a second gain stage, or a
  higher cap with more limiter headroom) is out of scope for this plan.

If the episodes are already around -16 LUFS, loudness is not the gap and Phase 2 reorders (see Risks).

## Phase 1: pitch quality (trivial, ship first)

**Shipped.** `PlaybackQuality.swift` is the single choice described below, tested in `PlaybackQualityTests.swift`.

Set `audioTimePitchAlgorithm` on the `AVPlayerItem` in `AVPlayerEngine.load(url:startPosition:)`.

- `.spectral` when rate != 1.0 (higher quality for sped-up speech, more CPU).
- `.timeDomain` is the current default on iOS 15+ and is cheaper. Keep it as the fallback for Apple Watch
  and low-power mode.
- Make it a single `PlaybackQuality` choice read by the engine, not a scattered conditional.
- Test: unit test that the engine sets the algorithm for a rate change (the engine already has a fake
  `PlayerEngine` seam in tests).

Expected effect: cleaner speech at 1.25x and above. No effect at 1.0x.

## Phase 2: real volume boost and loudness normalization (the main win)

**Shipped**, matching the approach below: tap, gain, compressor, limiter, per-episode and streamed-estimate
gain, the three-level setting, and the HLS fallback (`LoudnessTap.swift`, `LoudnessProcessor.swift`,
`LoudnessFollower.swift`, `AudioAnalyzer.swift`, tested in `LoudnessProcessorTests.swift`,
`LoudnessFollowerTests.swift`, `VolumeBoostTests.swift`, `PerEpisodeLoudnessTests.swift`).

`AVPlayer.volume` cannot go above 1.0, so gain must be applied in the audio path.

### Approach: `MTAudioProcessingTap` on the AVPlayerItem

Attach a tap through `AVMutableAudioMix` on the item's audio track. It keeps `AVPlayer`, so the existing
queue, now-playing, remote commands, rate handling, seeking and background behavior are untouched. Do not
move to `AVAudioEngine` for this: `AVAudioPlayerNode` wants files or buffers, which would mean rebuilding
streaming, buffering and seek, and the risk is much larger than the gain.

Tap processing chain (mono or stereo float, in the tap's process callback):

1. Per-episode gain (dB), from the loudness estimate below.
2. A soft-knee compressor, light (about 2:1 above -24 dBFS, slow release) so quiet voices come up without pumping.
   **Shipped only at High** (`VolumeBoost.usesCompressor`, `LoudnessTap.swift:100-101`); Normal applies gain and
   limiting without compression.
3. A limiter at about -1 dBFS so the gain can never clip. **Shipped as a sample-peak limiter**
   (`LoudnessProcessor.swift:138-139`), not true-peak — true-peak (inter-sample) limiting, as proposed here,
   was not implemented.

All DSP lives in a small, allocation-free C or Swift-with-unsafe-pointers type (`LoudnessProcessor`) with no
locks in the callback. Parameters are passed through atomics so the UI can change them live. **Shipped as
separate atomic fields** (`LoudnessTap.swift:20-25`), each stored on its own, so the callback may briefly see a
mix of old and new values; there is no single coherent snapshot.

### Where the gain comes from

- Downloaded episodes: analyze once after download with `AVAssetReader` (K-weighted loudness per ITU-R BS.1770
  / EBU R128 on a background queue), store `integratedLUFS` and `samplePeak` with the episode in the store
  (**shipped** as `samplePeak`, not the `truePeak` proposed here — see `AudioAnalyzer.swift:66-68`,
  `Migrations.swift:78-82`). Gain = target minus measured, clamped.
- Streamed episodes: no whole-file measurement is available. Start with a neutral gain plus the compressor and
  limiter, run a short-window running loudness estimate, and ease the gain toward target (slow, over several
  seconds, never jumpy). **Shipped** with a much shorter warm-up than proposed here: `LoudnessFollower` settles
  in 0.8 s (`LoudnessFollower.swift:9,34`), not the 30 to 60 seconds this plan originally called for. Persist
  the estimate when the episode finishes or downloads.

Target: -16 LUFS integrated (the common podcast target; Apple's own guidance is -16 LUFS for stereo, with a peak
under -1 dBTP). Clamp gain to +12 dB and -12 dB.

### User-facing setting

"Volume boost" in Player settings (already advertised in the README), three levels:

- Off: today's behavior — but only when Voice Clarity is also off. **Shipped:** the tap is bypassed only when
  both Volume Boost and Voice Clarity are off (`AVPlayerEngine.swift:274-279`); with Volume Boost Off and Voice
  Clarity on, the tap stays attached and `LoudnessTap` still applies the EQ.
- Normal: normalize to -16 LUFS.
- High: normalize to about -14 LUFS plus the compressor, for noisy environments.

Default: Normal is the proposed default, to match or beat Apple Podcasts out of the box. **Shipped:** new
installs default to Off (`VolumeBoost.swift:22-31`) until the Step 0 on-device listening check against Apple
Podcasts is done; flipping `VolumeBoost.defaultLevel` to `.normal` is the one remaining step for this phase. It
is a global setting first. A per-show override can follow, as Apple does for Enhance Dialogue.

### Constraints and known limits

- `MTAudioProcessingTap` works on progressive files (mp3, m4a) and local files. It has historically not
  worked on HLS streams. If a feed serves HLS audio, fall back to the Phase 1 setup with `volume` unchanged
  and show nothing broken. Verify against Jimmy's real feeds before committing.
- Tap on watchOS and CarPlay: CarPlay shares the iPhone engine and is covered. The Watch target
  (`JimmyWatch`) needs its own check and may ship Off only.
- Bypass the tap entirely when both Volume Boost and Voice Clarity are Off, so there is no cost.
- The sleep-timer fade keeps using `AVPlayer.volume`. It runs after the processing, so it is unaffected.

### Files

- New, shipped with different final names than proposed here: `Playback/LoudnessProcessor.swift`,
  `Playback/LoudnessTap.swift`, `Playback/LoudnessFollower.swift`, `Playback/AudioAnalyzer.swift` (proposed here
  as `LoudnessAnalyzer.swift`), `Playback/VoiceEQ.swift` (Phase 4).
- Change: `AVPlayerEngine.swift` (attach tap in `load`), `VolumeBoost.swift` (the setting), the episode store
  model (`AudioAnalysis`), Player settings UI.
- Schema: additive fields only. **Shipped** as migration `v26_audio_analysis` (`Migrations.swift:78-82`),
  registered with `Store`'s `DatabaseMigrator` per CONTRIBUTING.md's schema-change rule, adding
  `integratedLUFS`, `samplePeak` and `silenceRanges` to existing stores.

### Tests

- Unit: gain math, limiter never exceeds -1 dBFS (sample peak, as shipped) on a synthetic +6 dB sine and a
  full-scale square wave, compressor ratio on a known ramp, clamp behavior.
- Golden files: 3 short fixtures (quiet voice, loud voice, music bed). Process offline through
  `LoudnessProcessor` and assert output LUFS is within 1 LU of target.
- Manual: A/B against Apple Podcasts on the Step 0 episodes, same device, same volume.
- Real-time safety: run the tap under Instruments (Audio System Trace). No allocations or locks in the callback.

## Phase 3: skip silence that actually works

**Shipped**, matching the approach below for downloaded episodes: analysis during the Phase 2 pass stores
silence ranges per episode (`AudioAnalyzer.swift`, `AppModel+Playback.swift:52-69`), and playback skips them
with a `timeSaved` counter (`Playback.swift:520-534`, `skipSilenceIfNeeded`), tested in `SkipSilenceTests.swift`.
Remaining as planned: streamed episodes still aren't skipped until analyzed (by design, not guessed in real
time).

Do not gate audio in the tap, because that does not make the episode shorter.

- Downloaded episodes: during the Phase 2 analysis pass, also record silence ranges (below about -45 dBFS for
  at least 0.4 s). Store them with the episode.
- Playback: when the playhead enters a stored range, either seek past it, or (smoother) ramp `rate` up to
  about 4x until the range ends, then ramp back. Keep a 100 to 150 ms pad at each end so words are not clipped.
- Streamed episodes: no skipping until analyzed. Do not guess in real time.
- Setting: "Skip silence" on/off, plus a running "time saved" counter, which is a good thing to show.
- Test: fixtures with known pauses, assert ranges within 50 ms, and that skipping never cuts into speech.

## Phase 4: dialogue enhancement (only if still needed)

**Shipped** as the "Voice Clarity" toggle (`VoiceEQ.swift`, tested in `VoiceEQTests.swift`): an 80 Hz high-pass
plus a +2.5 dB presence peak at 3 kHz, matching the high-pass and presence-boost part of the proposal below.
**Not shipped:** the noise gate proposed below — `VoiceEQ` is two filters only, no gate.

Apple's Enhance Dialogue in Apple Podcasts is its own on-device ML feature and has no public API that a
third-party app can call, as far as public sources show. If Phases 1 to 3 do not close the gap, add a cheap
speech EQ in the same tap (high-pass at about 80 Hz, gentle 2 to 4 kHz presence boost, light noise gate) as a
"Voice clarity" toggle. A model-based approach is a separate, larger project and should not be started now.

## Order and size

| Phase | Work | Size | Risk |
| --- | --- | --- | --- |
| 0 | Measure baseline | 0.5 day | none |
| 1 | `.spectral` pitch | under 0.5 day | low |
| 2 | Tap, gain, limiter, analysis, setting | 4 to 6 days | medium (real-time audio, HLS) |
| 3 | Skip silence from analysis | 2 to 3 days | low to medium |
| 4 | Voice clarity EQ | 1 to 2 days | low |

Ship Phase 1 alone as a small PR. Phase 2 in two PRs: processor plus tests first, wiring and setting second.

## Risks

- Phase 0 shows episodes already near -16 LUFS. Then the gap is something else (for example Enhance Dialogue,
  or Apple using a different source file or bitrate). Re-measure with Enhance Dialogue off in Apple Podcasts
  and compare the files, then revisit the order.
- HLS feeds bypass the tap. Mitigation: measure how many of Jimmy's feeds are HLS.
- Aggressive compression sounds worse than none. Keep the default light, and expose only the three levels.

## Sources

- Apple, AVPlayerItem `audioTimePitchAlgorithm` documentation (timeDomain default on iOS 15+, spectral for higher quality).
- Apple, `MTAudioProcessingTap` and `AVMutableAudioMix` documentation.
- Apple, iOS 26 Apple Podcasts notes (Enhance Dialogue): https://podcasters.apple.com/support/5549-iOS-26-whats-new-for-apple-podcasts
- ITU-R BS.1770 / EBU R128 for loudness measurement.

The tap-versus-engine choice, the targets and the effort sizes above are recommendations to confirm, not
verified facts.
