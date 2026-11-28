# Motion and interaction plan (all apps and site)

Status: plan for review. No code. Same file is meant to live as docs/motion.md in Boaz, Jimmy and Edison.
Pillars: simplicity, stability, accuracy. Bar: amazing, not fine.

## 0. Principle and global rules
Motion shows what the object physically does. If nothing moved, no motion. Every transition answers: what moved, from where, around what axis.
- Transform and opacity only. No layout animation. (Blur only on small elements.)
- Springs on native, one shared curve on web.
- Every motion has a reduced-motion twin (quick fade or a cut). Low Power Mode too.
- Always interruptible. Never blocks input.
- One hero transition per screen. The rest are small.
- Dependency: the Duo unfold must match the real device motion from Chen's reference. The reel he sent (10 UI/UX tips) does not show the Duo, so the Duo still needs its own reference clip.

## A. Shared motion spec
Durations: fast 180ms, standard 320ms, hero 700-900ms.
Springs: snappy (response 0.35, damping 0.86), settle (response 0.55, damping 0.82).
Web curve: fast start, soft settle (single cubic-bezier, defined once).
Edison: extend docs/ui-style-guide.md instead of adding a new file.

## A2. Chen's tips from the reel, applied
(Reel: "10 Design tips for better UI/UX". Tip 10 is a comment prompt, not a tip.)
1. Pulse to confirm. Boaz: bookmark saved, tab pinned, link copied. Jimmy: downloaded, queued, followed. Edison: copied to shelf, screenshot saved. Site: form sent, download started. 250ms, scale 1.0 to 1.04 to 1.0, with a check.
2. Expand the same element. Boaz: tab to tab peek or command bar. Jimmy: artwork to Now Playing (exists). Edison: thumbnail to editor. Site: mini card to full scene.
3. Crossfade icons with blur. Jimmy play/pause, downloaded state. Boaz reload/stop, lock. Edison tool swaps. Native: symbol content transitions (check blurReplace availability in the SDK first). Web: scale 0.9, blur 4px, opacity, small elements only.
4. Rubber band past the edge. Custom drag surfaces only: Boaz sidebar width and tab reorder, Jimmy mini player drag and scrubber ends, Edison shelf drag. Resistance curve past the limit.
5. Reveal with masks. Site poster letters (exist), Edison image reveal after capture, Jimmy artwork load-in over a blurred placeholder. On web, clip-path on one composited element at a time.
6. Stage the focus. Dim background to about 35% and scale it to 0.98 in 180ms: Boaz popups and command bar, Jimmy sleep timer and speed sheets, Edison annotate mode, site overlays.
7. Fitts's law. Audit targets: 44pt minimum, primary action in thumb reach. Boaz toolbar and rail, Jimmy mini player, Edison toolbar, site download buttons.
8. Hick's law. Fewer visible choices: Boaz menus and command bar grouped, Jimmy secondary actions in a More menu, Edison default four tools, site nav of three. Design review, no animation.
9. Doherty threshold (under 400ms). Optimistic UI: Jimmy like/follow/queue update at once and roll back on failure, Boaz new tab appears at once, Edison thumbnail shows before processing, site placeholders for images. Measure with os_signpost on native and performance marks on web.

## A3. Carry, don't cut (from Chen's third reel: Glide Studio, "Don't cut. Carry.")
Three written rules. They apply to Boaz, Jimmy, Edison and the site.

1. Shared element. The thing the user tapped is the thing that becomes the next screen. It morphs into the page it opens. No cut, no fade-swap.
   Native: matchedGeometryEffect or navigationTransition(.zoom) with matchedTransitionSource. Web: one element animated with transform from its origin rect to its target rect (FLIP), never two elements cross-fading.
2. Reverse symmetry. Back is the exact reverse of forward: same element, same path, same duration, symmetric easing (ease-in-out, or the same spring), shrinking into its original slot. The origin must still exist and be visible when it returns (lists that reorder must return to the right row).
   Test: record forward and back, play the back clip reversed. It should match.
3. Origin-anchored menus. A menu or popover grows from the control that opened it (transform-origin at that control) and closes back into it. Everything behind dims (stage the focus, tip 6). Never appear from screen center.

Per app:
- Boaz: tab to tab peek, command bar from its trigger, popups and menus from their button, Duo panels from the hinge. Rule 3 sharpening: "anchors to trigger" means transform-origin = trigger center, closing runs back into the same point, and the dim layer fades with it. Dismiss by tap-outside is also reverse-symmetric.
- Jimmy: Now Playing zoom (rule 1, exists), back zoom to the same row (rule 2, check), sleep timer/speed/chapter sheets grow from their control (rule 3).
- Edison: capture lifts into thumbnail, thumbnail grows into the editor and shrinks back to the same corner (1, 2). Shelf menus from their button (3).
- Site: scenes (below), any future nav menu or dropdown from its nav item. Today the nav is plain links with no menu, so rule 3 has nothing to apply to yet.

Acceptance checklist for every transition PR: names its shared element, shows forward and reverse frames, states its origin point, and notes Reduce Motion behavior.

## A4. Ten niche visual hacks (Chen's fourth reel: "10 Niche Design Hacks", under 50 seconds)
This reel is static visual craft, not motion. Rules for polish on every surface (SwiftUI and CSS). Reduced motion does not apply, but contrast and Dark Mode do.

1. Concentric radius. A nested rounded shape uses outer radius = inner radius + the padding between them. SwiftUI: ConcentricRectangle / .containerShape where available, else compute it. CSS: border-radius: calc(var(--inner) + var(--pad)). Applies to cards inside cards, thumbnails in rows, the Duo bezel and screen, site phone and Mac mocks.
2. Alpha borders. Borders and dividers are the foreground color at low opacity (about 8-15%), never a fixed grey, so they adapt to any background and to Dark Mode.
3. OKLCH palettes. Define colors in OKLCH so equal lightness steps look equal. Web: oklch() custom properties. Native: keep asset colors, but derive tints and states by lightness only (Color(.displayP3)).
4. OKLCH gradients. Interpolate gradients in oklch (CSS: linear-gradient in oklch, ...) to avoid the grey middle. Native has no equivalent switch: add a mid stop by hand to any two-hue gradient.
5. Matched icon weight. Icon stroke weight matches the neighboring text weight at the same size. SwiftUI: Image(systemName:).font(...) / .imageScale with the same Font as the label; avoid mixing a bold icon with regular text.
6. Masked edges. Scrolling carousels and lists fade at the edges with a mask gradient instead of hard-clipping. SwiftUI: .scrollEdgeEffectStyle or mask(LinearGradient). CSS: mask-image on the scroller.
7. Blurred icon swaps. Icon changes crossfade with scale and blur (this is A2 tip 3, same rule).
8. Dark Mode depth. In dark UI, raised surfaces are lighter, not darker or shadowed. Menus and cards sit one lightness step above the page.
9. Dynamic viewport. Use svh/dvh, never 100vh, on mobile web (site already follows this for pinned scenes).
10. Multiply blending. Product images on white backgrounds sit on tinted cards via mix-blend-mode: multiply, so the white drops out. Web only, for screenshots and app images on the site.

## Mapping
Boaz: 1 (Duo bezel/screen radii, tab pills inside sidebar), 2 (sidebar and popup dividers), 8 (popups, command bar), 5 (toolbar icons vs labels), 6 (tab strip edge fade). Needs Mac/Xcode and eyes.
Jimmy: 1 (artwork inside rows), 5 (transport and queue icons), 6 (Discover carousels), 8 (Now Playing panel, sheets). Needs device.
Edison: 1 (Hub cards, editor chrome), 2 (card borders), 5, 8 (shelf over dark). Needs Mac build.
Site: 1 (phone and Mac mock bezels; check Jimmy scene, Edison scene), 2, 4 (Jimmy purple and Edison orange gradients), 6 (app/poster carousels), 9 (done), 10 (Mac screenshots on the Boaz page, Edison screenshots). Pure code, verifiable here.

Caution: the site's dark mode is a whole-page invert filter, so OKLCH tuning and rule 8 do not work there as written: inverting makes raised surfaces darker. A real dark mode (own dark tokens) would be needed first. Flag, don't fix now.

## B. Boaz
- Duo posture change (fold, open, rotate): layout follows the hardware. Rail and content split across both screens when open, one screen when folded, reorient on turn. SwiftUI matchedGeometryEffect for items that move between layouts, snappy spring, driven by size class and geometry, not timers. Boaz already has an unfolded portrait duo layout; this animates existing layouts.
- Tab open/close/switch: tab grows from the tap point, closes by collapsing toward the sidebar.
- Space switch: horizontal slide, light sidebar parallax.
- Command bar, pills, popups: scale from 0.96 plus opacity, anchored to trigger, no bounce.
- Mac: same spring values. Sidebar collapse uses the native sidebar width animation.
- No animation over web content while a page loads.
Needs: Mac/Xcode build and a device (CI checks compile and tests only). Duo reflow needs a real Duo or an iPad with Stage Manager. Pure code: tokens, layout-state logic.
Placement: release/0.5.0 has stacked PRs in flight, so this file waits as a draft. Motion work goes on its own PR after Chen approves.

## C. Jimmy
Facts from the repo: deployment target iOS 27.0 (project.yml), so zoom transitions need no fallback. Already used in AppShell, QueueView, DiscoverView, LibrarySupportViews. AccessibilityService has a reduce-motion flag.
1. Audit: list every transition, tag hero/small/none, confirm each consults reduce-motion (the flag exists; its use everywhere is unconfirmed).
2. Polish: Now Playing zoom follows the finger and is interruptible. Zoom back returns to the correct row even when lists reorder. Play/pause symbol morph. Skip: small directional nudge plus haptic. Sleep timer, speed, chapters, transcript open from the control that launched them. Scrub: no animation, direct follow. Watch and widgets: no custom motion.
Needs an iPhone for feel. Pure code: the audit and token alignment.

## D. Edison (Mac, menu bar: capture, annotate, shelf)
Facts from the repo: macOS 14+, no iOS target, no image search mentioned in README or docs. The plan follows the real product. The image-search branch is marked and conditional.
The captured image is the hero object.
1. Capture: the dragged region lifts off the screen (small scale-up, shadow) and settles as a corner thumbnail.
2. Annotate: thumbnail grows into the editor from where it sits. Closing reverses it.
3. Save: image shrinks and travels to the menu-bar icon or Hub shelf, which settles with a brief pulse.
4. Quick paste (command-number): chosen card lifts and fades toward the cursor, 180ms.
5. Shelf search: field stays put, results settle in with 20ms stagger capped at 8 rows.
6. Hub cards: hover lift 2pt max. No motion on data refresh unless the row is new.
Conditional branch, only if image search exists: the screenshot becomes the query. It pins top-left as a thumbnail, one soft scan sweep (transform-only, one pass, no looping spinner), results settle in beside it. A tapped result zooms up with the query thumbnail still visible.
Guardrails: hero motion only on capture and save. Layer transforms and NSVisualEffectView, no AppKit layout animation.
Needs: Mac build. Test capture overlay on multi-display and Retina. The fixtures workflow (docs/pasteboard-fixture-workflow.md) can supply deterministic screenshots.

## E. Site (chenkahana.com)
By payoff:
1. Boaz Duo section (live; redo to match the real Duo reference).
2. Jimmy: phone mock, mini player artwork expands to the full player on scroll.
3. Edison: Mac mock, region lifts off, shrinks into the menu bar, shelf settles open.
4. Hero poster letters on the shared curve.
5. Page transitions: simple fade and translate only.
6. Download section: optional small hinge peek on the QR card.
Guardrails: one pinned scene per page, svh sizing, pre-decoded Wix-hosted images, static reduced-motion fallback, split snippets under the 12K cap. Verify with scripted screenshots at 6 scroll points on desktop and a 390px frame. iPhone feel is Chen's check. The autoplay loop stays as the fallback.

## F. Order of work
1. Match the real Duo motion on the site. Chen approves.
2. Motion spec (A) plus cheap tips: pulse, stage the focus, Doherty and Fitts audits, Hick review.
3. Jimmy audit and polish (C).
4. Boaz tab, space, popup motion, then Duo reflow (B), after the 0.5.0 stack lands.
5. Edison capture, save, shelf (D).
6. Site Jimmy and Edison scenes (E2, E3) in parallel with 3-5.
Each app step is its own PR with green CI. Chen checks on a device before the next.

## Honest markers
- Pure code, verifiable without a device: motion spec, Jimmy audit, site scenes, Fitts/Hick/Doherty audits.
- Needs a Mac/Xcode build or CI: all Swift changes.
- Needs a device or Chen's eyes: Duo reflow, player gestures, capture overlay, all feel.
