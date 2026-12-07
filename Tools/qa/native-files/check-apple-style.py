from pathlib import Path
import sqlite3
import sys

root = Path(sys.argv[1]).resolve(strict=True)
candidates = list(root.rglob("jimmy.db"))
assert len(candidates) == 1 and candidates[0].is_file(), candidates
path = candidates[0]
print("store:", path.relative_to(root), "wal:", path.with_name(path.name + "-wal").exists())
with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
    db.execute("PRAGMA query_only=ON")
    rows = db.execute("SELECT title, feedURL FROM podcasts ORDER BY title").fetchall()
    print("subscriptions:", rows)
    assert rows == [
        ("QA Apple-Style Cedar", "http://127.0.0.1:18761/apple-style-cedar.xml"),
        ("QA Apple-Style Orchard & News", "http://127.0.0.1:18761/apple-style-orchard.xml"),
    ], rows
    eps = db.execute("SELECT p.title, e.title FROM episodes e JOIN podcasts p ON p.id=e.podcastID ORDER BY p.title").fetchall()
    print("episodes:", eps)
    assert eps == [(title, "Fixture Episode") for title, _ in rows], eps
print("QA_APPLE_STYLE_OPML_PERSISTED_VERIFIED")
