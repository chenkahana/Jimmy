from pathlib import Path
import shutil
import sys
import xml.etree.ElementTree as ET

root = Path(sys.argv[1]).resolve(strict=True)
out = Path(sys.argv[2])
path = root / "tmp" / "jimmy_subscriptions.opml"
assert path.is_file(), f"No app-generated OPML at {path.relative_to(root)}"
doc = ET.parse(path)
assert doc.getroot().tag == "opml"
entries = sorted((n.attrib["xmlUrl"], n.attrib.get("title", n.attrib.get("text"))) for n in doc.findall(".//outline") if "xmlUrl" in n.attrib)
print("exported feeds:", entries)
assert entries == [
    ("http://127.0.0.1:18761/apple-style-cedar.xml", "QA Apple-Style Cedar"),
    ("http://127.0.0.1:18761/apple-style-orchard.xml", "QA Apple-Style Orchard & News"),
], entries
shutil.copyfile(path, out / "jimmy_subscriptions.generated.opml")
print("QA_NATIVE_EXPORT_APP_DATA_GENERATED_OPML_TEMP_BYTES_VERIFIED (not a user-visible OPML save)")
