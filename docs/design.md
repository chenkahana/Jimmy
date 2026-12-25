# Jimmy design

Calm, artwork-first, native. Jimmy is a sibling of Boaz: a neutral app where the shows supply the color.

## The optical bar (standing standard, Chen 2026-11-28)

Chen's bar for every product he ships (Boaz, Jimmy, Edison, the site): "This is the level of details we need to
achieve." All UI work and UI reviews in this repo check against it:

- **Optical spacing over equal-number padding.** Equal pixel values rarely look equal; adjust per side until the
  visual weight is balanced.
- **Concentric border radii.** Nested rounded elements share a center: outer radius = inner radius + the gap
  between them.
- **Icons sized relative to text.** Size icons in line-height units (lh/em), aligned optically to cap height and
  baseline, never in absolute pixels that ignore the text they sit next to.
- **Balanced visual gaps.** Judge whitespace by eye: gaps between groups read larger than gaps within them.

Reviews are screenshot reviews, not code-value reviews: numerically equal but optically off is a reject.

## Principles

1. **Content or control.** Every element on screen is artwork, text the listener reads, or something they tap.
   No decorative icons, eyebrow labels, glows, intro cards or wordmarks.
2. **Artwork is the color.** The UI is system background and label colors. The only other color comes from show
   artwork: the Now Playing backdrop, the podcast hero, glass tinted at 0.35–0.45. Text on artwork color must
   pass WCAG 4.5:1.
3. **One accent, three jobs.** Signal marks the primary action, the unplayed dot and the progress fill. Nothing else
   is tinted, except swipe actions: they use system colors (`JimmyDesign.SwipeTint`) so a revealed action never
   reads as disabled.
4. **Native first.** `TabView`, `List`, `Form`, `.searchable`, `.swipeActions`, `contextMenu`,
   `ContentUnavailableView`, sheets with detents, `.glass` / `.glassProminent`, zoom transitions, SF Symbols. Custom
   code only for the Now Playing hero and the artwork-color pipeline.
5. **Lists, not cards.** Group with sections, whitespace and weight. Shadows only on the Now Playing artwork and a lifted
   Queue row: in dark mode a shadow is invisible, so depth comes from the system's elevated backgrounds and glass.
6. **Liquid Glass on controls only.** Never on content, never glass on glass. Inside glass, use flat fills.
7. **Precise copy.** "38 min left", "Played", "Couldn't refresh 3 shows. Try again." Title-case labels, never all
   caps. An empty state says what will appear and offers one action. No emoji.
8. **Motion answers a touch.** Nothing animates on appear. Haptics only when something is committed, through
   `.sensoryFeedback(_:trigger:)`. No `asyncAfter` to time UI.
9. **Bold in one place: Now Playing.** Everything else is quiet.

## Tokens (`Jimmy/Views/Components/DesignSystem.swift`)

| | Value |
|---|---|
| Accent (Signal) | `#3139FB`, dark `#5563FF` (`AccentColor` asset). Boaz's light value; the dark value is lighter than `#3139FB` but keeps white text on filled buttons at 4.5:1 |
| Neutrals | `systemBackground`, `label`, `secondaryLabel`, `tertiaryLabel`, `separator`, grouped backgrounds in `Form`. No `Color.white`/`.black` for text or surfaces, except white on a filled accent |
| New colors | An asset with light, dark and both Increase Contrast variants, checked at 4.5:1 (text) and 3:1 (icons) on the surfaces they sit on |
| Appearance | Every screen follows the system or the in-app setting. Only Now Playing forces its scheme, from its artwork backdrop. Never `.drawingGroup()` over materials or vibrancy: the material renders black |
| Artwork color | `ArtworkColorExtractor`, made legible before use |
| Type | `Font.jimmy(_:)` at the system text styles' sizes, scaling with Dynamic Type: Nunito for app-owned text on iPhone, Watch and widgets. Regular for body and metadata, SemiBold for headlines and Bold for title styles; Medium and SemiBold for emphasis. System-owned chrome and glyphs outside Nunito’s character set can use system fonts; show notes and transcripts at line spacing 6. `monospacedDigit()` for times. No `design: .rounded`, no fixed point sizes except capped transport glyphs |
| Spacing | 4, 8, 12, 16, 24, 32; system list margins |
| Radius | artwork 0.18 × side (continuous), nested shapes concentric, sheets and panels use the system radius |
| Motion | panels `.snappy(duration: 0.3)`, paging `.spring(response: 0.38, dampingFraction: 0.82)`, press scale 0.95; Reduce Motion `.easeOut(duration: 0.2)` |
| Haptics | queue add, remove, reorder drop |

## Screens

**Shell.** Tabs: Queue, Library, Search (`Tab(role: .search)`, trailing; its landing page is Discover). The mini
player is `.tabViewBottomAccessory` showing art, title, time left and play. Settings, Import, Stats and Feedback open
from Library's `ellipsis.circle` menu.

**Episode rows.** One row everywhere, starting from the Queue: artwork, then the title in `.headline`, then
footnote secondary metadata, then a thin accent progress line once an episode is started. Artwork is square, 56 pt
(60 pt in the Queue), scaled with Dynamic Type up to 88 pt, radius 0.18 × side; it is the episode's own cover, else
the show's, else a neutral slot that never changes the row's height. Rows sit on the system background with 8 pt
vertical padding, 12 pt between artwork and text and one hairline that starts where the text does. Opening the
episode is the artwork and text; Play/Pause or More is a sibling control with a 44 pt target. At accessibility
sizes the row stacks: artwork and the control on top, the text across the full width below.

**Queue.** A plain `List` of episode rows. Title in two lines, then "Show · 42 min left · 3d", and Play/Pause at the
end. When the episode loaded in the player is first, it sits under "Now Playing" (with a `waveform` in its row) and
the next row starts "Up Next"; otherwise the queue stays one list in its own order and the loaded episode is marked
in its row. Hold and drag reorders with the team board's motion (the row lifts and tilts under the finger, the rows
around it make room, and it flies into its slot on release); Edit shows the native reorder handles. Swipe actions
(Play Next and Played leading; Remove from Queue and Download trailing,
Remove has to be tapped, not full-swiped), `contextMenu`, Undo after a removal. Footer: "4 episodes · 2 h 10 min
left". Empty: "Queue Is Empty" / "Episodes you add appear here." / Browse Shows.

**Now Playing.** Large artwork, the episode's cover else the show's, with its own blurred glow behind it. In dark
appearance the cover supplies the light: a black base with one soft wash of the cover's color centered a little above
the artwork, faded out before the timeline, so the controls always sit on black. In light appearance, and with Reduce
Transparency, a flat backdrop sampled from the cover (dimmed to luminance 0.05 in dark); a color too bright or too dark
to carry text leaves the system background. Title (title2 bold, two lines), then the show (body, secondary) with a
chevron that opens it, scrubber with elapsed and remaining time (they grow while dragging, in reserved space). Transport
(back, play, forward at the configured intervals) is flat glyphs with no capsule: Play is the largest, 72 pt targets
for Play and 56 pt for the skips. Stacked, it sits midway between the timeline and the utility row. Speed, Sleep and
Chapters open one shared bottom panel; chapters show their lengths. When the player has room (the open iPhone Duo), a
square artwork sits beside a 300–480 pt column of the same controls, the pair centered: the column gets 360 pt before
the cover grows to at most 520 pt or the height under the top bar, and the player stacks when the cover would drop under
240 pt or at accessibility text sizes. One `AnyLayout` changes axis, so the artwork keeps its identity when the Duo folds.

**Library.** Artwork grid, adaptive columns, title under each, small accent unplayed count. Segmented Shows / Episodes
/ Downloads. `.searchable`. Episodes uses the episode row with the show name and no description; its actions are in
the context menu.

**Podcast.** The artwork as a full-width hero behind the bars, faded into the page top and bottom (square, at most
480 pt), then title, author, Follow (`.glassProminent`), description in three lines with More. On a wide page (the open
iPhone Duo) the whole cover, 30% of the width within 160–220 pt and never cropped, sits beside a leading column of the
same title, author, Follow and description, when that leaves the column at least 280 pt; otherwise, and at
accessibility text sizes, the page stacks. Then an "Episodes" heading and episode rows: title in up to three lines, a two-line plain-text description,
then "3d · 22 min" (no show name), an accent dot while unplayed, and a More menu with the row's commands. A played
episode shows a tappable Played that marks it unplayed. A show seen from Search before it is followed offers Play
only, since its episodes aren't saved yet. Episode show notes in New York, tint only on links.

**Search / Discover.** Recent searches, Top Shows as a numbered list (it's a ranking), categories as a list. Loading
uses `redacted(.placeholder)` on real rows.

**Onboarding.** Shown once, on a first launch with an empty library. A `List` of source apps (installed ones first),
each saying what comes over; one `.glassProminent` action at the bottom; Skip in the toolbar. A source screen gives
numbered steps and one action (Choose File, Paste, Sign In). The import lists every show, with artwork filling in as
each is added, under "Found 42 shows" and a progress bar. It ends with what came over and Open Queue or Open Library.

**Settings.** `Form` with sections Appearance, Playback, Library, Sharing, Sync, Backup & Transfer, Assistant, About, and
the destructive action last. Explanations go in section footers. The version appears once, in About.

## iPhone Duo

The scene resizes while Jimmy runs: closed, the outer screen is tall; open or half-open, the inner screen is wider than
tall. Folded (and on any screen under 600 pt across, upright), Jimmy stays in portrait; open, it rotates. In every
posture iOS 27 puts the tab bar in a vertical rail on the trailing edge. Layouts follow the size they
are given (`onGeometryChange`, size classes, adaptive grids), never the screen (`UIScreen.main`) or the device idiom,
and change axis through one view tree so state survives a fold. Animation durations are seconds, not frames: never
scale them by the display's refresh rate.

## Checks for every UI change

- Screenshots in light and dark, at AX5 text size, with Increase Contrast, Reduce Motion and Reduce Transparency.
- On an iPhone Duo simulator: closed, open and half-open, folding with the screen open.
- `rg -n 'tracking\(|uppercased\(\)|LinearGradient|\.shadow\(|design: \.rounded|font\(\.system\(size|sparkles|ultraThinMaterial'`
  over the touched views returns nothing, except the Now Playing artwork shadow, the capped transport glyphs and the podcast hero's fade mask.

## Themed appearance

System stays the existing Jimmy appearance. Optional named palettes read the shared suite role values from
`Jimmy/Resources/catalog.generated.json` (private design review #21, source `ac78072`, catalog `0.1.0-proposal.3`). The
bundle is generated, not an independently authored Jimmy palette. Change the canonical catalog first, regenerate all app
copies together, and check byte parity before release. Jimmy rejects a resource whose full byte checksum differs from the
Design pin, even when the metadata still decodes; launch falls back to System. Save and preview local custom themes without changing podcast artwork
or writing preferences until the listener explicitly saves or applies. A successful save atomically replaces one local
preferences document before the UI acknowledges it. Native surfaces still own playback controls, artwork, layout,
and accessibility behavior. This adapter does not change Queue cards, their backgrounds, or the independent #186 review gate.
