# Hebrew interface (#231)

## Cause

- `Jimmy/Localizable.xcstrings` has 88 keys; the app shows several hundred texts. The widgets, the watch app and
  JimmyKit have no catalog at all, and there is none for App Shortcuts phrases or Info.plist texts.
- Text that is a `String` before SwiftUI sees it is never looked up: helper views with `title: String`
  (`detailSubsection`, `DiscoverSectionTitle`, `LibraryDownloadsList.section`, Settings `footer`), enum raw values
  (`PodcastDetailViewModel` sort and filter), literals joined with `+`, ternaries into a `String`
  (`ExpandedNowPlayingView`, `EpisodeDetailView`), `EpisodeRowModel.timeLabel`, `QueueTimeFormat`, toasts, errors.
- Counts are joined by hand (`"1 episode" : "\(n) episodes"`) or use `^[…](inflect: true)`, which has no Hebrew.

## Design

- One catalog per bundle: app, widgets, watch, and JimmyKit (`defaultLocalization: "en"`, `bundle: .module`), plus
  `AppShortcuts.xcstrings` and `InfoPlist.xcstrings` in the app. English stays the key, so English can't change.
- `String` values become `String(localized:)`; helper views take `LocalizedStringKey`/`LocalizedStringResource`.
  Joined literals become multi-line literals. Raw values stay as stored identifiers and get a `title`.
- Counts are one key with an integer (`%lld episodes`) and `one`/`other` in English, `one`/`two`/`other` in Hebrew.
- A key whose English word has two meanings gets its own key with a default value (Play Next in the failure alert).
- Apple's topic names and the preset notes are data; a `Topics` table and a `ThemeNotes` table translate the known
  ones for display, and an unknown one shows as it is. Filtering still uses the original value.
- Dates, sizes, percents and relative times use Foundation formats. Clock times keep digits.
- Titles inside a sentence are wrapped by Foundation's own bidi isolation of format arguments; hand-joined metadata
  lines use `QueueTimeFormat.line`, which isolates each part.
- Not translated: publisher text, app and brand names, model prompts and tool output, logs, `#if DEBUG` screens.

## Glossary

| English | Hebrew | | English | Hebrew |
|---|---|---|---|---|
| Queue | תור | | Episode | פרק |
| Library | ספרייה | | Show | תוכנית |
| Discover | גילוי | | Podcast | פודקאסט |
| Settings | הגדרות | | Follow / Unfollow | מעקב / הפסקת מעקב |
| Play / Pause | ניגון / השהיה | | Following | במעקב |
| Played / Unplayed | הושמע / לא הושמע | | Chapters | פרקי משנה |
| Playback | השמעה | | Bookmark | סימנייה |
| Download | הורדה | | Transcript | תמלול |
| Now Playing / Up Next | מתנגן כעת / הבאים בתור | | Sleep timer | טיימר שינה |
| Backup / Restore | גיבוי / שחזור | | Theme | ערכת נושא / ערכה |

Actions are nouns or infinitives, never imperatives or gendered forms. Two old entries break that and change:
"נגן בהמשך" and "טוען פרקים".

## Edge cases

- Counts 0, 1, 2, 5; numbers next to Hebrew and English titles; quotes “ ”.
- `SettingsView` decides success from the English word "Successfully": it must use a value, not the text.
- Long Hebrew in segmented controls, buttons and the Now Playing bottom row.
- Queue and Library names mentioned in sentences match the tab names.

## Tests

- Every catalog key has a translated Hebrew value with the same format specifiers, and `one`/`two`/`other` for counts.
- Key strings resolve in Hebrew in the app and in JimmyKit, with counts 1, 2 and 5.
- Every key the compiler extracts from a build is in its catalog (a short script, run in CI after the build).
- Screens looked at in Hebrew on the simulator with synthetic data.
