from pathlib import Path
from subprocess import run
import json
import sys
import xml.etree.ElementTree as ET

product, harness, rss = [Path(x) for x in sys.argv[1:4]]
guid, leg = sys.argv[4:]
assert leg in ('stock', 'candidate')
run([sys.executable, str(harness / 'prepare.py'), str(product), str(harness), str(rss), guid], check=True)
channel = ET.parse(rss).find('channel')
items = channel.findall('item')
source = (harness / 'ExactRSSHeldFeedTests.swift').read_text()
for marker, title in [('BASELINE_TITLE_PREFIX', items[1].findtext('title')), ('TARGET_TITLE_PREFIX', items[0].findtext('title'))]:
    # Names are source data from RSS, JSON-quoted as Swift text literals.
    source = source.replace('"' + marker + '"', json.dumps(title.split(' - ', 1)[0], ensure_ascii=False))
source = source.replace('EXPECT_VISIBLE_WHILE_HELD', 'true' if leg == 'candidate' else 'false')
(product / 'Tests' / 'JimmyTests' / 'ExactRSSHeldFeedTests.swift').write_text(source)
