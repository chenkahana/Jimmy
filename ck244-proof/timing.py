"""Hosted timing experiment: exact app source pins, QA-only controlled bypass."""
from pathlib import Path
import sys
proof=Path(sys.argv[1])
def edit(path, updates):
 p=Path(path); s=p.read_text()
 for old,new in updates:
  assert s.count(old)==1,(path,old,s.count(old))
  s=s.replace(old,new)
 p.write_text(s)

edit('Jimmy/CK244Fixture.swift',[
('    static func installTouchObserver()', '''    private static var timingIndex = 0
    private static let sequence = [0, 1, 1, 0, 1, 0, 0, 1]
    private static var timing: [String: (index: Int, lane: Int, before: UInt64, prepared: UInt64)] = [:]

    static func nextTimingSample() -> (index: Int, lane: Int) {
        let index = timingIndex
        timingIndex += 1
        return (index, sequence[index % sequence.count])
    }

    static func timingPrepared(_ title: String, _ index: Int, _ lane: Int, _ before: UInt64, _ prepared: UInt64) {
        timing[title] = (index, lane, before, prepared)
    }

    static func installTouchObserver()'''),
('        let now = DispatchTime.now().uptimeNanoseconds\n        let touchDelta', r'''        let now = DispatchTime.now().uptimeNanoseconds
        if let stage = timing.removeValue(forKey: title), let touch = start.touchEnd {
            log.notice("TIMING_AB \(stage.index) lane=\(stage.lane) episode=\(title, privacy: .public) touch_handler=\(start.action - touch) prep=\(stage.prepared - stage.before) wait=\(now - stage.prepared) total=\(now - touch)")
        }
        let touchDelta'''),
])
path='Jimmy/Views/QueueView.swift'
a=Path(path).read_text()
start='        if !isCurrent { CK244Fixture.tap(episode.title) }'
# Both arms in both binaries execute the same fixture bookkeeping.
prefix=start+'''
        let sample = CK244Fixture.nextTimingSample()
        let beforePrep = DispatchTime.now().uptimeNanoseconds'''
suffix='''
        let afterPrep = DispatchTime.now().uptimeNanoseconds
        CK244Fixture.timingPrepared(episode.title, sample.index, sample.lane, beforePrep, afterPrep)
        Task {'''
if '        let handoff = queueArtworkHandoff\n        let token' in a:
 edit(path,[
  (start,prefix),
  ('        let token = handoff?.tapped(', '        let token = sample.lane == 0 ? handoff?.tapped('),
  ('            reduceMotion: reduceMotion\n        )\n        Task {', '            reduceMotion: reduceMotion\n        ) : nil'+suffix)
 ])
else:
 edit(path,[(start+'\n        Task {',prefix+suffix)])
edit('CK244UITests/MotionCases.swift',[
('    @MainActor func testHandoff() throws {', '''    @MainActor func testTiming() throws {
        let app = app("timing-experiment", current: "Alder")
        // 8 counterbalanced blocks. The fixture stays the same in both builds.
        for _ in 0..<32 {
            for next in ["Birch", "Alder"] {
                try coordinate(app, next).tap()
                verifyMini(app, next)
            }
        }
    }

    @MainActor func testHandoff() throws {'''),
])
