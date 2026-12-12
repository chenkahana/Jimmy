from pathlib import Path
import sys
proof = Path(sys.argv[1])
dest = Path.cwd()
def patch(path, old, new):
    p = dest / path
    s = p.read_text()
    assert s.count(old) == 1, (path, old, s.count(old))
    p.write_text(s.replace(old, new))
(dest/'Jimmy/CK244Fixture.swift').write_text((proof/'fixture.swift').read_text())
patch('Jimmy/JimmyApp.swift', '                await DemoLibrary.seed(into: model)',
      '                if CK244Fixture.enabled { CK244Fixture.installTouchObserver(); await CK244Fixture.seed(model) }\n                else { await DemoLibrary.seed(into: model) }')
patch('Jimmy/Utilities/BulletproofImageCache.swift', '    func memoryCachedImage(for url: URL) -> UIImage? {',
      '    func ck244Seed(_ image: UIImage, for url: URL) { cacheImage(image, for: url) }\n\n    func memoryCachedImage(for url: URL) -> UIImage? {')
p = dest/'Jimmy/Views/QueueView.swift'
s = p.read_text()
needle = '        guard !editMode.isEditing else { return }'
ix = s.index(needle,s.index('    private func play(_ episode: Episode, isCurrent: Bool'))
end = ix + len(needle)
p.write_text(s[:end] + '\n        if !isCurrent { CK244Fixture.tap(episode.title) }' + s[end:])
patch('Jimmy/App/AppModel+Playback.swift', '        guard let playback else { return }\n        await ensureEpisodeIsSaved(episode)',
      '        CK244Fixture.request(episode.title)\n        guard let playback else { return }\n        await ensureEpisodeIsSaved(episode)')
patch('Jimmy/Views/QueueView.swift', '.accessibilityHint("Shows episode details")',
      '.accessibilityIdentifier("ck244.row.\\(episode.title)")\n                    .accessibilityHint("Shows episode details")')
patch('Jimmy/Views/QueueView.swift', '.accessibilityLabel(model.isPlaying ? "Pause" : "Play")',
      '.accessibilityLabel(model.isPlaying ? "Pause" : "Play")\n            .accessibilityIdentifier("ck244.play.\\(episode.title)")')
patch('Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift', '.accessibilityHint("Opens Now Playing")',
      '.accessibilityIdentifier("ck244.mini")\n                .accessibilityHint("Opens Now Playing")')
patch('Jimmy/JimmyApp.swift', '            configureTips()', '            if !CK244Fixture.enabled { configureTips() }')
p = dest/'Jimmy/Views/Components/QueueArtworkHandoff.swift'
if p.exists():
    mini = dest/'Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift'
    import re
    text = mini.read_text()
    text, count = re.subn(r'(updateDestination\()frame(?=[,)])', r'\1CK244Fixture.destinationFrame(frame)', text)
    assert count == 1, ("candidate destination registration", count)
    mini.write_text(text)
    patch(str(p), '        flight = candidate',
          '        flight = candidate\n        if CK244Fixture.enabled { CK244Fixture.log.notice("FLIGHT \\(CK244Fixture.mode, privacy: .public) \\(candidate.episodeID.uuidString, privacy: .public)") }')
    p.write_text('import OSLog\n' + p.read_text())
qa = dest/'CK244UITests'
qa.mkdir()
(qa/'MotionCases.swift').write_text((proof/'ui.swift').read_text())
for file in ['CK244Touch.h', 'CK244Touch.m']:
    (qa/file).write_text((proof/file).read_text())
p = dest/'project.yml'
s = p.read_text()
assert s.count('\nschemes:\n') == 1
p.write_text(s.replace('\nschemes:\n', '''
  CK244UITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [CK244UITests]
    dependencies:
      - target: Jimmy
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.chenkahana.Jimmy.CK244UITests
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: Jimmy
        SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated
        SWIFT_OBJC_BRIDGING_HEADER: CK244UITests/CK244Touch.h
schemes:
  CK244Proof:
    build:
      targets:
        Jimmy: all
        CK244UITests: [test]
    test:
      targets:
        - CK244UITests
'''))
