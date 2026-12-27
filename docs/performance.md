# Speed

What Jimmy costs on a named machine, and how to measure it again.

## How to measure

```bash
make bench PART=package SIM="iPhone 18 Pro"
make bench PART=app SIM="iPhone 18 Pro"
```

Each number is printed as a `JIMMY_BENCH` line when it is measured, and again at the end from `build/bench.txt`.
Everything is built with optimization.

In CI, the Speed benchmarks workflow runs the app part for pull requests whose title starts with `Speed:`, or either
part when started by hand. It is not a required check, so it can't hold up a merge. It has 20 minutes, and the
measuring has 240 seconds from the first test. A run that takes longer prints what it has, says what is missing and
passes. Never raise the limits: measure less, or split the part.

The library is made up: 6,000 or 17,050 episodes with descriptions, and 5,000 of them started for the sync numbers.
A CI Mac is a virtual machine, so compare its numbers with each other, not with a phone.

## Baseline: the package

Commit `f13500d`, [run 52119795348](https://github.com/chenkahana/Jimmy/actions/runs/52119795348). Apple M1 (virtual),
3 cores, macOS 27.0.1, Xcode 27.3 (27C47). These run on the Mac itself, not in a simulator. Medians of 3 to 5 runs.

### Search, per query

| Query | 6,000 episodes | 17,050 episodes | 17,050 with FTS5 (prototype) |
|---|---|---|---|
| `g` | 0.9 ms | 2.4 ms | not measured |
| `gar` | 2.2 ms | 2.8 ms | 4.8 ms |
| `garden mystery` | 24.6 ms | 78.6 ms | 1.1 ms |
| `zzqx`, found nowhere | 20.2 ms | 50.6 ms | 0.1 ms |

The Library also waits 250 ms after the last key before it searches.

### Show page

| | 600 episodes | 2,000 episodes |
|---|---|---|
| Read the episodes | 8.3 ms | 26.3 ms |
| The same without descriptions (prototype) | 0.9 ms | 3.2 ms |
| Read again because a position was saved in another show | 8.7 ms | 26.8 ms |

### iCloud sync, 17,050 episodes, 5,000 started

| | Time |
|---|---|
| Whole sync, nothing changed | 207 ms |
| Whole sync, one position changed | 227 ms |
| First sync of a new device | 646 ms |
| Read the document (87 KB) | 13.5 ms |
| Merge two documents | 1.0 ms |
| Write the document | 11.3 ms |
| Save a position, no sync running | 0.08 ms |
| Save a position during a sync | 130 ms (47 to 168) |

### Audio, per minute of stereo 44.1 kHz AAC

| | Time |
|---|---|
| Whole analysis before playing (loudness and silence) | 76.8 ms |
| Decoding alone | 55.3 ms |
| Loudness alone | 34.5 ms (23.2 with vDSP, prototype) |
| Silence alone | 11.1 ms |
| While playing, boost off | 7.1 ms |
| While playing, boost normal | 395 ms |
| While playing, boost high and voice clarity | 526 ms |

## Baseline: the app

Not measured yet: launch, scrolling, tabs, covers, sync on the main thread, importing 87 shows, tap to sound, and the
first launch after the update that builds the search index.
