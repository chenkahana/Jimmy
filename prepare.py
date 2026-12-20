import hashlib
import json
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

product, harness, rss, target_guid = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]
content = rss.read_bytes()
tree = ET.fromstring(content)
channel = tree.find('channel')
items = channel.findall('item')
assert len(items) > 2 and items[0].findtext('guid') == target_guid
assert len([i for i in items if i.findtext('guid') == target_guid]) == 1
show_title = channel.findtext('title')
before_title = items[1].findtext('title').split(' - ', 1)[0]
after_title = items[0].findtext('title').split(' - ', 1)[0]
assert before_title != after_title and max(len(before_title), len(after_title)) <= 40
proof_dir = product / 'Jimmy' / 'ExactFeedProof'
proof_dir.mkdir()
(proof_dir / 'Proof-after.xml').write_bytes(content)
# Preserve all namespaces, content and RSS bytes except for the first <item> block.
start, end = content.index(b'<item>'), content.index(b'</item>') + len(b'</item>')
before = content[:start] + content[end:]
assert ET.fromstring(before).find('channel/item/guid').text == items[1].findtext('guid')
(proof_dir / 'Proof-before.xml').write_bytes(before)
shutil.copy(harness / 'JimmyExactFeedProof.swift', proof_dir)

p = product / 'Jimmy' / 'JimmyApp.swift'
s = p.read_text()
old = '''        let model = AppModel(
            databasePath: databasePath,'''
new = '''        let proofFetcher = ExactFeedProof.isRequested ? ExactFeedProof.makeFetcher() : FeedFetcher()
        let model = AppModel(
            databasePath: databasePath,'''
assert s.count(old) == 1
s = s.replace(old, new)
old = '''legacyInput: (isRunningUnitTests || isDemoLibrary) ? { nil } : { AppModel.legacyInputFromDisk() }'''
assert s.count(old) == 1
s = s.replace(old, old + ',\n            feedFetcher: proofFetcher')
old = '''        if isDemoLibrary {
            Task {
                await DemoLibrary.seed(into: model)'''
new = '''        if ExactFeedProof.isRequested {
            precondition(isDemoLibrary, "Use a disposable simulator store")
            Task { await ExactFeedProof.seedAndNavigate(model: model) }
        } else if isDemoLibrary {
            Task {
                await DemoLibrary.seed(into: model)'''
assert s.count(old) == 1
s = s.replace(old, new)
old = '''        guard !isRunningUnitTests else {
            return
        }

        switch newPhase'''
new = '''        guard !isRunningUnitTests, !ExactFeedProof.isRequested else {
            return
        }

        switch newPhase'''
assert s.count(old) == 1
s = s.replace(old, new)
s = s.replace('if !isRunningUnitTests {', 'if !isRunningUnitTests && !ExactFeedProof.isRequested {')
p.write_text('import JimmyKit\n' + s)

p = product / 'project.yml'
s = p.read_text()
needle = '          - "*.entitlements"'
assert s.count(needle) >= 1
s = s.replace(needle, needle + '\n          - ExactFeedProof/*.xml\n      - path: Jimmy/ExactFeedProof/Proof-before.xml\n        buildPhase: resources\n      - path: Jimmy/ExactFeedProof/Proof-after.xml\n        buildPhase: resources', 1)
needle = '  JimmyTests:\n'
assert s.count(needle) == 1
s = s.replace(needle, '''  ExactFeedRefreshUITests:
    type: bundle.ui-testing
    platform: iOS
    sources:
      - path: ExactFeedRefreshUITests
    dependencies:
      - target: Jimmy
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: org.jimmy.ExactFeedRefreshUITests
        SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: Jimmy
''' + needle)
needle = 'schemes:\n'
assert s.count(needle) == 1
s = s.replace(needle, '''schemes:
  ExactFeedRefreshProof:
    build:
      targets:
        Jimmy: all
        ExactFeedRefreshUITests: [test]
    test:
      targets:
        - ExactFeedRefreshUITests
''')
p.write_text(s)
ui = product / 'ExactFeedRefreshUITests'
ui.mkdir()
source = (harness / 'ExactFeedRefreshUITests.swift').read_text()
# Fixture values become a string literal, not a command.
for needle, value in (('"BASELINE_TITLE_PREFIX"', before_title), ('"TARGET_TITLE_PREFIX"', after_title), ('"PODCAST_TITLE"', show_title)):
    assert source.count(needle) == 1
    source = source.replace(needle, json.dumps(value, ensure_ascii=False))
(ui / 'ExactFeedRefreshUITests.swift').write_text(source)
print(json.dumps({'fixture_before_sha256': hashlib.sha256(before).hexdigest(),
                  'fixture_after_sha256': hashlib.sha256(content).hexdigest(),
                  'before_item_count': len(items) - 1, 'after_item_count': len(items)}, separators=(',', ':')))
