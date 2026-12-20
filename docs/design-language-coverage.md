# Jimmy and the shared Design Language

This is the iPhone application of the shared rules. The shared Design Language owns the rules and theme data; this file records Jimmy-specific choices and what was checked. It does not change the Queue's approved layout, its default palette, or the authored theme presets.

| Rule | Jimmy implementation and limits |
| --- | --- |
| 1. Share alignment lines | Queue rows already share an artwork edge, text edge and trailing control column. The player and podcast page reuse the same spacing tokens. Preserve those alignments rather than re-spacing the Queue. |
| 2. Give shared links a preview | Site metadata is not part of native UI. Jimmy's own native sharing stays on the system share sheet; preview cards produced by external podcast links are outside Jimmy's control. |
| 3. Keep motion smooth | Existing SwiftUI motion uses the common Reduce Motion gate. Mini-player Reduce Motion leaves a static title. The artwork audio envelope asks for a 60 Hz update when active; that is not a measured frame-rate guarantee. |
| 4. Keep a color's shades at the same hue | The new washes vary one tint's opacity and the shadow darkens its source color. Stock and custom theme role relationships are owned by the shared catalog and aren't rewritten here. |
| 5. Keep compact button labels on one line | The shared primary action uses its icon and one-line label where they fit; on narrower widths the text gets the line to itself. Accessibility Dynamic Type preserves natural wrapping rather than shrinking. Native controls outside this component were not exhaustively checked. |
| 6. Ease the edges of fades | The podcast hero, mini-player title edges and Now Playing artwork wash use the same smooth opacity curve. Existing Queue card paint and gestures are unchanged. |
| 7. Distinguish 0 from O in codes | No access-code entry in the audited native flows. Durations use monospaced digits; don't turn ordinary numbers into code typography. |
| 8. Fade overlapping content as a group | Now Playing composites the backdrop and its artwork wash as one surface. The floating Queue ghost is grouped before applying its shadow; the resting card is unaffected. |
| 9. Extend selection past the text | A currently playing Queue row uses the whole card to indicate selection without moving its title. Theme picker choices also have a checkmark and accessibility selection trait, not color alone. |
| 10. Reuse the system | These changes use central `JimmyDesign` shadow/opacity tokens and existing shared palette roles. No extra theme list or alternate accent is introduced. |
| 11. Keep keyboard focus visible | Native controls retain the system focus behavior; no focus effect is disabled by this change. External-keyboard and Full Keyboard Access movement across all screens is not verified. |
| 12. Prevent sideways page scrolling | The mini-player clips long titles within its own bounded label; the Queue already verifies fixed row width for long English and Hebrew. Intended carousels remain scrollable. No claim about every screen. |
| 13. Keep small text readable | Jimmy's caption/detail tokens use regular or medium text with Dynamic Type; `.thin` in the sampled image empty state applies to a large symbol, not small copy. |
| 14. Say what went wrong | Settings and subscription alerts use words and give a retry where relevant. Playing, paused and played states have accessible text. |
| 15. Keep full-screen height stable on mobile web | Native safe areas and geometry handle app screens; CSS `svh` is not applicable to these SwiftUI screens. |
| 16. Tint shadows where the background is colored | Now Playing cover and transport shadows borrow the backdrop; the lifted Queue card shadow borrows the Queue canvas. Neutral glass and the Reduce Transparency fallback retain neutral shadows. No new resting-card shadow. |
| 17. Hang opening quotation marks | No typographic pull quote in the audited native flows. Don't alter ordinary punctuation in episode titles or alert copy. |

Test the real touch path on an iPhone simulator: open Queue, start the offline episode, open Now Playing, verify the visible controls, and close back to Queue. Capture the Queue and both Now Playing appearances from the disposable demo library during the existing Queue touch suite. Inspect the exported stills or recorded simulator separately from the touch assertions. Keep keyboard, large-text and measured frame-rate verification separate from these portrait checks.
