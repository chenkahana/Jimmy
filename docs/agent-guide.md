# Agent guide for Jimmy

Read CONTRIBUTING.md and README.md first. This is the short version for AI coding agents and reviewers. (AGENTS.md is git-ignored in this repo by design, so the guide lives here.)

## How to work here (people and AI agents)

- **One concern per pull request.** Small diffs review well, by people and by AI reviewers. Say what changed and why in the first lines of the description.
- **Prove it.** UI changes carry before and after screenshots or a short recording. Say what was checked on a device, what only in the simulator, and what was not checked.
- **Keep CI green.** Do not merge on red. Do not edit generated files by hand.
- **No personal data** in code, tests, screenshots, logs or issues. Use fixtures.
- **AI review comments are advice.** Answer each one: fix it, or reply with the reason. A human decides to merge.
- **Privacy first.** Anything new that leaves the device needs a privacy-policy and manifest update in the same PR.

## Design rules that apply to every change

- **Simple, stable, accurate.** Prefer less UI. Never show a state the app cannot back up.
- **Never block on the network.** Render from local data first, then refresh in the background (stale-while-revalidate). Start independent requests in parallel. Test cold start with a throttled network.
- **Feel fast.** Skeletons over spinners. A spinner only after a short delay (about 200 to 300 ms). Say what is happening ("Checking 12 sources"), never a bare "Loading". Update at once and confirm after (optimistic UI), roll back on failure. Prefetch the next item. Keep transitions short (about 0.2 s for utility moves).
- **One shape tells the story.** For file drop and import, one pill goes idle, hover, absorb, progress, done, and stays interruptible. Success is the pill, not a modal.
- **Accessibility is part of done.** VoiceOver labels, Dynamic Type, Reduce Motion crossfade instead of motion.

## Linear workflow

Work is tracked in Linear: workspace **Edison**, team **EDI**, projects **Boaz**, **Jimmy**, **Edison**, **Website**. Labels say who owns a task: **Claude** or **Codex**.

1. Pick tasks that carry your label, highest priority first. Do not take another label's task.
2. Set the issue to **In Progress** when you start.
3. Link the pull request on the issue and move it to **In Review** when it is open.
4. Set **Done** only with proof: merged, CI green, and for UI work screenshots or a recording. If something was not verified, say so on the issue and leave it In Review.
5. Stuck or waiting on a person? Comment what you need, and leave the status honest.
6. Update Linear on every move: status changes, PR links, and proof comments (what was checked, on what, and what was not).
7. Every ticket carries a version label (Boaz 0.5.0 or 0.5.1, Jimmy 7.2 or 7.3, Edison, Site). Put one on every new ticket before you start it.
