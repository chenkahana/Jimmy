"""QA-only: replicate native rapid taps and trace the shared playback boundaries."""
from pathlib import Path

def patch(path, old, new):
    p=Path(path)
    s=p.read_text()
    assert s.count(old)==1,(path,old,s.count(old))
    p.write_text(s.replace(old,new))

p='Jimmy/App/AppModel+Playback.swift'
patch(p,'import MediaPlayer','import MediaPlayer\nimport OSLog')
patch(p,'        await ensureEpisodeIsSaved(episode)\n        await playback.load(episode: episode, startPlaying: startPlaying)\n        await enqueue(episode.id, at: 1)',r'''        let rapidProbe = CK244Fixture.mode == "rapid-probe"
        await ensureEpisodeIsSaved(episode)
        if rapidProbe { CK244Fixture.log.notice("PLAYBACK ENSURED \(episode.title, privacy: .public)") }
        await playback.load(episode: episode, startPlaying: startPlaying)
        if rapidProbe { CK244Fixture.log.notice("PLAYBACK LOAD_RETURN \(episode.title, privacy: .public)") }
        await enqueue(episode.id, at: 1)
        if rapidProbe { CK244Fixture.log.notice("PLAYBACK ENQUEUE_RETURN \(episode.title, privacy: .public)") }''')
p='Packages/JimmyKit/Sources/JimmyKit/Playback/Playback.swift'
patch(p,'import Foundation','import Foundation\nimport OSLog')
patch(p,'''        await flush()

        let progress = await progressStore.loadProgress(for: episode.id)

        currentEpisode = episode''',r'''        let probe = ProcessInfo.processInfo.environment["CK244_MODE"] == "rapid-probe"
        let probeLog = Logger(subsystem: "com.chenkahana.Jimmy.CK244", category: "proof")
        if probe { probeLog.notice("PLAYBACK LOAD_ENTER \(episode.title, privacy: .public)") }
        await flush()
        if probe { probeLog.notice("PLAYBACK FLUSH_RETURN \(episode.title, privacy: .public)") }

        let progress = await progressStore.loadProgress(for: episode.id)
        if probe { probeLog.notice("PLAYBACK PROGRESS_RETURN \(episode.title, privacy: .public)") }

        currentEpisode = episode
        if probe { probeLog.notice("PLAYBACK PUBLISH \(episode.title, privacy: .public)") }''')
p='CK244UITests/CK244Touch.h'
patch(p,'CK244RapidPairError(CGPoint first, CGPoint second);','CK244RapidPairError(CGPoint first, CGPoint second);\nNSString * _Nullable CK244RapidProbeError(CGPoint first, CGPoint second, double gap);')
p='CK244UITests/CK244Touch.m'
patch(p,'NSString *CK244RapidPairError(CGPoint first, CGPoint second) {','NSString *CK244RapidProbeError(CGPoint first, CGPoint second, double gap) {')
patch(p,'        double offset = 0.092 * i;', '        double offset = gap * i;')
patch(p,'offset + 0.040', 'offset + (gap < 0.067 ? gap * 0.60 : 0.040)')
with Path(p).open('a') as file:
    file.write('\nNSString *CK244RapidPairError(CGPoint first, CGPoint second) {\n    return CK244RapidProbeError(first, second, 0.092);\n}\n')
p='CK244UITests/MotionCases.swift'
patch(p,'    @MainActor func testRapid() throws {',r'''    @MainActor func testRapidProbe() throws {
        // Each sample starts from a new seeded store and playback of Alder.
        // Offset is just a stimulus; analysis uses measured UIKit and request times.
        for (index, gap) in [0.033, 0.055, 0.092, 0.092, 0.055, 0.033, 0.055, 0.033, 0.092].enumerated() {
            let app = app("rapid-probe", current: "Alder")
            let birch = try coordinate(app, "Birch")
            let cedar = try coordinate(app, "Cedar")
            let issue = CK244RapidProbeError(birch.screenPoint, cedar.screenPoint, gap)
            XCTAssertNil(issue, issue ?? "")
            if issue == nil {
                // Observe the settled identity, not a brief Cedar during an older in-flight request.
                Thread.sleep(forTimeInterval: 2)
                let mini = app.buttons["ck244.mini"]
                let label = mini.exists ? mini.label : "(missing)"
                print("PROBE_SAMPLE \(index) nominal=\(gap) settled=\(label)")
                XCTAssertTrue(label.contains("Cedar"), "sample \(index): \(label)")
            }
            app.terminate()
        }
    }

    @MainActor func testRapid() throws {''')
