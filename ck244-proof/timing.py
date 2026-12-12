"""QA-only timing: preserve taps, product play entry and original request boundary."""
from pathlib import Path

def edit(path, updates):
    p = Path(path)
    s = p.read_text()
    for old, new in updates:
        assert s.count(old) == 1, (path, old, s.count(old))
        s = s.replace(old, new)
    p.write_text(s)

edit('Jimmy/CK244Fixture.swift',[
('    static func installTouchObserver()', r'''    struct Timing {
        let index: Int
        let lane: Int
        var prepStart: UInt64 = 0
        var prepEnd: UInt64 = 0
        var submitStart: UInt64 = 0
        var submitEnd: UInt64 = 0
        var taskEntry: UInt64 = 0
        var argumentReady: UInt64 = 0
    }
    private static var timingIndex = 0
    private static let sequence = [0, 1, 1, 0, 1, 0, 0, 1]
    static var timing: [String: Timing] = [:]

    static func nextTimingSample() -> Timing {
        defer { timingIndex += 1 }
        return Timing(index: timingIndex, lane: sequence[timingIndex % sequence.count])
    }

    static func installTouchObserver()'''),
('        let touchDelta =',r'''        if let stage = timing.removeValue(forKey: title), let touch = start.touchEnd {
            let split = [
                start.action - touch,
                stage.prepStart - start.action,
                stage.prepEnd - stage.prepStart,
                stage.submitStart - stage.prepEnd,
                stage.submitEnd - stage.submitStart,
                stage.taskEntry - stage.submitEnd,
                stage.argumentReady - stage.taskEntry,
                now - stage.argumentReady,
                now - touch,
            ].map(String.init).joined(separator: ",")
            log.notice("TIMING_AB \(stage.index) lane=\(stage.lane) episode=\(title, privacy: .public) ns=\(split, privacy: .public)")
        }
        let touchDelta ='''),
])
path = 'Jimmy/Views/QueueView.swift'
start='        if !isCurrent { CK244Fixture.tap(episode.title) }'
prefix=start+'''
        var timingSample = CK244Fixture.nextTimingSample()
        timingSample.prepStart = DispatchTime.now().uptimeNanoseconds'''
suffix='''
        timingSample.prepEnd = DispatchTime.now().uptimeNanoseconds
        timingSample.submitStart = DispatchTime.now().uptimeNanoseconds
        Task {
            let timingTaskEntry = DispatchTime.now().uptimeNanoseconds'''
if '        let handoff = queueArtworkHandoff\n        let token' in Path(path).read_text():
    edit(path, [
        (start,prefix),
        ('        let token = handoff?.tapped(', '        let token = timingSample.lane == 0 ? handoff?.tapped('),
        ('            reduceMotion: reduceMotion\n        )\n        Task {',
         '            reduceMotion: reduceMotion\n        ) : nil'+suffix),
    ])
else:
    edit(path,[(start+'\n        Task {',prefix+suffix)])
edit(path,[
    ('                await appModel.play(episode.asPlaybackEpisode())', '''                let timingArgument = episode.asPlaybackEpisode()
                let timingArgumentReady = DispatchTime.now().uptimeNanoseconds
                if var sample = CK244Fixture.timing[episode.title] {
                    sample.taskEntry = timingTaskEntry
                    sample.argumentReady = timingArgumentReady
                    CK244Fixture.timing[episode.title] = sample
                }
                await appModel.play(timingArgument)'''),
    ('        }\n    }\n\n    private func remove(_ episodeID: UUID)', '''        }
        timingSample.submitEnd = DispatchTime.now().uptimeNanoseconds
        CK244Fixture.timing[episode.title] = timingSample
    }

    private func remove(_ episodeID: UUID)'''),
])
edit('CK244UITests/MotionCases.swift',[
    ('    @MainActor func testHandoff() throws {', '''    @MainActor func testTiming() throws {
        let app = app("timing-experiment", current: "Alder")
        for _ in 0..<32 {
            for next in ["Birch", "Alder"] {
                try coordinate(app, next).tap()
                verifyMini(app, next)
            }
        }
    }

    @MainActor func testHandoff() throws {'''),
])
