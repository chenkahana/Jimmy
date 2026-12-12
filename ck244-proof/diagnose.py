"""Add read-only probes to the detached 62cf116 simulator test build, not the PR."""
from pathlib import Path
def edit(name, pairs):
    p = Path(name)
    s = p.read_text()
    for old, new in pairs:
        if s.count(old) != 1:
            raise ValueError((name, old, s.count(old)))
        s = s.replace(old, new)
    p.write_text(s)

edit('Jimmy/Views/Components/QueueArtworkHandoff.swift', [
('    private(set) var arrived = false', r'''    private(set) var arrived = false
    @ObservationIgnored private var sourceTrace: [UUID: (Bool, CGRect?)] = [:]
    func diagnostic(_ episodeID: UUID) -> String {
        let source = sourceTrace[episodeID]
        return "registered=\(sources[episodeID] != nil) loaded=\(String(describing: source?.0)) sourceFrame=\(String(describing: source?.1)) accessory=\(String(describing: destination))"
    }

    func probe(_ message: String) {
        CK244Fixture.log.notice("GATE \(CK244Fixture.mode, privacy: .public) \(message, privacy: .public)")
    }'''),
('        if let image, let frame, Self.valid(frame) {',r'''        sourceTrace[episodeID] = (image != nil, frame)
        if let image, let frame, Self.valid(frame) {'''),
('        if destination != frame { invalidate() }',r'''        if destination != frame {
            probe("accessoryChanged old=\(String(describing: destination)) new=\(String(describing: frame))")
            invalidate()
        }'''),
('    /// Capture the tapped row',r'''    func burstAt(_ now: ContinuousClock.Instant) -> Bool {
        lastTap.map { $0.duration(to: now) < .milliseconds(180) } ?? false
    }

    /// Capture the tapped row'''),
('        guard pending?.token == token else { return }',r'''        guard pending?.token == token else { probe("before settle pending=false token=\(token)"); return }'''),
('        guard !Task.isCancelled, let candidate = pending, candidate.token == token else { return }',r'''        guard !Task.isCancelled, let candidate = pending, candidate.token == token else {
            probe("after settle pending=\(String(describing: pending?.token)) token=\(token) cancelled=\(Task.isCancelled)")
            return
        }
        probe("after settle destinationStable=\(destination.map { Self.matches(candidate.destination, $0) } ?? false) systemReduce=\(UIAccessibility.isReduceMotionEnabled)")'''),
])
edit('Jimmy/Views/Components/EpisodeArtwork.swift', [
('                .onGeometryChange(for: CGRect?.self)', r'''                .onAppear {
                    CK244Fixture.log.notice("ROW id=\(episodeID.uuidString, privacy: .public) candidates=\(candidates.count) loaded=\(image != nil)")
                }
                .onGeometryChange(for: CGRect?.self)'''),
])
edit('Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift', [
('                            .onGeometryChange(for: CGRect.self)', r'''                            .onAppear {
                                CK244Fixture.log.notice("MINI id=\(episode.id.uuidString, privacy: .public) handoffEnvironment=\(queueArtworkHandoff != nil)")
                            }
                            .onGeometryChange(for: CGRect.self)'''),
])
edit('Jimmy/Views/QueueView.swift', [
('        let handoff = queueArtworkHandoff\n        let token', r'''        let handoff = queueArtworkHandoff
        let currentAtTap = appModel.playback?.currentEpisode?.id
        let reduceAtTap = reduceMotion
        let fixtureSnapshot = handoff?.diagnostic(episode.id) ?? "coordinatorMissing"
        let tapTime = ContinuousClock.now
        let burst = handoff?.burstAt(tapTime) ?? false
        let beforeCapture = DispatchTime.now().uptimeNanoseconds
        let token'''),
('            reduceMotion: reduceMotion\n        )\n        Task {', r'''            reduceMotion: reduceAtTap,
            at: tapTime
        )
        let captureNs = DispatchTime.now().uptimeNanoseconds - beforeCapture
        Task {'''),
('                if let token {\n                    await handoff?.accepted(token) {\n                        appModel.playback?.currentEpisode?.id == episode.id', r'''                let state: @MainActor () -> String = {
                    "requested=\(episode.id) acceptedEpisode=\(String(describing: self.appModel.playback?.currentEpisode?.id)) tab=\(ShellStore.shared.selectedTab) presentation=\(ShellStore.shared.presentation != nil) sheet=\(ShellStore.shared.sheet != nil) detail=\(self.selectedEpisodeDestination != nil) editing=\(self.editMode.isEditing)"
                }
                let summary = "postRequest \(state()) prior=\(String(describing: currentAtTap)) reduce=\(reduceAtTap) burst=\(burst) captureNs=\(captureNs) token=\(String(describing: token)) \(fixtureSnapshot)"
                CK244Fixture.log.notice("GATE \(CK244Fixture.mode, privacy: .public) \(summary, privacy: .public)")
                if let token {
                    await handoff?.accepted(token) {
                        handoff?.probe("atFlight \(state())")
                        return appModel.playback?.currentEpisode?.id == episode.id'''),
])
# Explain why a pending token disappeared, without changing any guard.
for name, labels in {
    'Jimmy/Views/AppShell.swift': ['Shell.selectedTab', 'Shell.presentation', 'Shell.sheet', 'Shell.reduceMotion'],
    'Jimmy/Views/QueueView.swift': ['Queue.scrollPhase', 'Queue.detail']
}.items():
    path = Path(name)
    source = path.read_text()
    import re
    index = iter(labels)
    def annotate(match):
        return 'queueArtworkHandoff' + match.group(1) + '.probe("' + next(index) + '"); ' + match.group(0)
    path.write_text(re.sub(r'queueArtworkHandoff(\??)\.invalidate\(\)', annotate, source))
# Track how Playback.load actually resolved, not just whether the Queue button entered AppModel.
edit('Jimmy/App/AppModel+Playback.swift', [
('        await playback.load(episode: episode, startPlaying: startPlaying)\n        await enqueue', r'''        await playback.load(episode: episode, startPlaying: startPlaying)
        CK244Fixture.log.notice("LOAD requested=\(episode.id.uuidString, privacy: .public) current=\(playback.currentEpisode?.id.uuidString ?? "nil", privacy: .public) playing=\(playback.isPlaying)")
        await enqueue'''),
])
for preamble in ['Jimmy/Views/QueueView.swift', 'Jimmy/App/AppModel+Playback.swift', 'Jimmy/Views/Components/EpisodeArtwork.swift', 'Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift']:
    p=Path(preamble)
    p.write_text('import OSLog\n' + p.read_text())
