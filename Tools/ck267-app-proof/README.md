# CK-267 full-app simulator proof, staged only

Product: draft #144, exact `09ec233f3790c23bf665a25063bf744a43f203d3`.
The disposable simulator app uses the exact shell, layout, gesture and animation code,
with an overlay that provides deterministic synthetic content and emits the actual
environment/animation decision at page selection. The overlay is not part of the
product draft, changes no production gate, and produces no raw results, app binaries,
listener data, or third-party assets. Run only after capacity is explicitly cleared.

The UI test asserts horizontal swipe with title/current-page change, vertical scroll
and maintained selection, tappable controls, and accessible page/link labels. It
changes real Reduce Motion in Simulator Settings. The app has to observe that change
and choose the immediate transition on swipe; the receipt is decision evidence, not
frame-by-frame timing. SwiftUI does not provide a hosted CI way to hear VoiceOver or
certify its focus order through XCTest; a person using VoiceOver on an interactive
simulator or a separate test device is still required. No live pick/art or playback
is approved here. No signing, TestFlight, build upload, or release.
