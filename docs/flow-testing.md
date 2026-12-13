# Flow and state-machine testing for Jimmy

Goal: walk every screen and every transition between them, automatically, and record what happens: state reached, screenshot, frame hitches. A transition that is jumpy, wrong, or stuck fails the run.

## 1. The state machine (what we model)
Top-level state is a tuple: `tab` x `player` x `sheet` x `network`.

- **tab**: Queue, Library (root, show detail, episode detail), Search/Discover (landing, results, show detail), plus the tab bar minimized after scroll.
- **player**: none (nothing playing, no accessory), mini (inline or expanded accessory), full (Now Playing sheet), full + panel (speed, sleep, chapters, transcript).
- **sheet**: none, Settings, Import (shortcut, file, paste, result), Downloads, Add by Feed URL, Assistant.
- **network**: online, offline (airplane mode or blocked host).

Transitions (events): select tab, tap show/episode/back, scroll (minimizes tab bar), tap mini player, drag or tap-close full player, open/close each panel and sheet, start/finish import, play/pause/skip, go offline/online, background and foreground the app, deep link, interrupt (second tap during an animation).

The model lives in one table in code (`JimmyUITests/FlowModel.swift`): state, event, expected next state, and the on-screen element that proves it (an accessibility identifier). The walker needs nothing else.

## 2. The walker
- Breadth-first walk over the table from a fixed demo library (`DemoLibrary`), so runs are repeatable and hold no personal data.
- Each step: send event, wait for the proof element, assert it, take a screenshot named `state-event-state`, record time to settle.
- Random-walk mode with a fixed seed adds 200 steps of mixed events, including interrupts, to catch states the table forgot. A failing seed is printed and replayable.
- After every step it also checks invariants: exactly one player visible, mini player present iff something is playing and the full player is closed, tab bar not stuck minimized after a tab change, no spinner older than 3 s, no two sheets.

## 3. Hitch and smoothness measurement
- XCUITest `XCTHitchMetric` and `XCTOSSignpostMetric` around heavy transitions: open and close full player, tab switch, scroll in Library and Discover, search typing. Budget from `docs/motion.md`: no hitch over 8 ms in the transition, settle under 0.5 s.
- Simulator numbers are a guide only. Final smoothness numbers are measured on a real device (Billy) and written in `docs/qa.md`.
- Screen recording of each transition frames is exported on the Mac and diffed by eye for jump (an element that changes position on one frame).

## 4. What runs where
- **CI (GitHub, simulator)**: the model walk, invariants, screenshots as artifacts (demo data only). Runs on pull requests that touch Views or navigation. Expected ~10 min. Hitch metrics run but only warn.
- **Mac with Billy**: hitch budgets and the visual check, before each TestFlight build.

## 5. Build order (small PRs)
1. `FlowModel.swift` with the state table and the proof identifiers, plus accessibility identifiers on the elements it needs. No behavior change.
2. Walker with the full path coverage, screenshots, invariants, CI job.
3. Hitch metrics for player open/close, tab switch, Library scroll.
4. Random walk with seed, interrupts, offline and background events.
5. Player collapse fix, with its own test in the walker (see issue below).

## 6. Now Playing collapse (first thing the harness must catch)
Chen found that collapsing Now Playing is jumpy, not seamless. Known facts from the code: the full player is a sheet with a zoom transition whose source is the artwork inside the tab bar's bottom accessory (`AppShell.swift`, `NativeMiniPlayerView.swift`). Hypotheses, not yet proven:
1. The source moves or re-renders while the sheet is open or closing, because the accessory switches between inline and expanded as the tab bar minimizes or restores, so the zoom lands on a different rectangle.
2. The backdrop color is set after an async artwork load, so the background changes during the dismiss.
3. Close by button goes through an extra main-queue hop, so the dismiss starts a frame late and the gesture and animation are not one motion.
Fix direction: keep the source artwork a stable rectangle while the player is open (freeze accessory placement), make the dismiss interactive and interruptible, set the backdrop before the first frame and never animate it during dismiss, drive close directly. Proof: walker test that records frames of the collapse and asserts the artwork's frame goes monotonically from the sheet position to the mini position with no jump, plus a hitch budget on device.
