# Task for Claude on Chen's Mac: repair the "Move Podcasts to Jimmy" shortcut

Needs a Mac with Shortcuts signed in to iCloud and Chen's iPhone with the TestFlight build. Nothing else can do this: the shortcut must be built, signed (`shortcuts sign`) and run on a real device.

## What is wrong
Build 202612020723 on Chen's iPhone (screen recording reviewed 2 Dec): tapping "Move Podcasts to Jimmy" asks "Allow to open Jimmy?", Jimmy opens back on the Apple Podcasts import page and nothing is added. A hand-off with shows would have shown progress, so the shortcut very likely sent an empty list. The shortcut has never been run on a real device.

Source: `Tools/shortcut/make_shortcut.py` writes: Get Podcasts from Library, Get Details of Podcast (property "Store ID"), Combine Text (new lines), URL Encode, Open `jimmy://import?text=<links>`. `Tools/shortcut/build.sh` signs it into `Jimmy/Resources/Move Podcasts to Jimmy.shortcut`.

## Do
1. Reproduce. On the iPhone open Shortcuts, run the shipped shortcut step by step (tap the shortcut name, "Show result" after each action, or open it in the editor and run actions one at a time). Find the first action that returns nothing or the wrong thing. Likely suspects: the property name "Store ID" (check which properties Get Details of Podcast really offers, the iOS 26/27 Shortcuts action may be named differently), Get Podcasts from Library returning only saved or downloaded shows, or the Podcasts permission prompt.
2. Build the working version in the Shortcuts editor on the Mac first, run it on the iPhone, and only when it sends real show ids or Apple Podcasts links, mirror it in `make_shortcut.py` (action identifiers and parameters copied from the working shortcut, export it and read its plist). Output must stay lines of Apple Podcasts links or ids, one per show. Jimmy's `LinkTextParser` also reads feed URLs and Apple Podcasts page links; see `Packages/JimmyKit/Sources/JimmyKit/Import/ImportFile.swift`.
3. If the shortcut cannot read the Store ID at all, send show names instead, one per line. Jimmy searches Apple's directory by name for text it cannot read as a link (check `LibraryImportSession.run(pastedText:)` and extend the parser if names are not yet accepted, with a test).
4. `Tools/shortcut/build.sh` to sign, commit the new `.shortcut` and script change on a branch, open a PR to main.
5. Verify on a real device: delete the old shortcut first (two copies of "Move Podcasts to Jimmy" already exist on Chen's phone), install through Jimmy (Settings, Import from Another App, Apple Podcasts, Add Shortcut), run it, confirm Jimmy shows "Added N shows" with N equal to the shows he follows, and lands in Library. Attach a screen recording to the PR.
6. Do not touch other app code, App Store Connect or signing settings. Jimmy ships TestFlight-only.

## Done when
A fresh install of the shortcut, run once, adds all followed shows and opens the Library; PR merged on green; the Apple Podcasts screen text still matches the steps.
