from pathlib import Path
import sqlite3
import sys
import time

root = Path(sys.argv[1]).resolve(strict=True)
wanted_shows = [("QA Apple-Style Cedar", "http://127.0.0.1:18761/apple-style-cedar.xml"), ("QA Apple-Style Orchard & News", "http://127.0.0.1:18761/apple-style-orchard.xml")]
wanted_eps = [(wanted_shows[0][0], "QA Cedar OPML Episode"), (wanted_shows[1][0], "QA Orchard OPML Episode")]
deadline = time.monotonic() + 90
while True:
    candidates = list(root.rglob("jimmy.db"))
    if len(candidates) == 1 and candidates[0].is_file():
        try:
            db = sqlite3.connect(candidates[0].as_uri() + "?mode=ro", uri=True, timeout=1)
            try:
                db.execute("PRAGMA query_only=ON")
                db.execute("BEGIN")
                shows = db.execute("SELECT title, feedURL FROM podcasts ORDER BY title").fetchall()
                episodes = db.execute("SELECT p.title, e.title FROM episodes e JOIN podcasts p ON p.id=e.podcastID ORDER BY p.title").fetchall()
                print("persisted snapshot:", shows, episodes, flush=True)
            finally:
                db.close()
            if shows == wanted_shows and episodes == wanted_eps:
                print("QA_APPLE_STYLE_OPML_PERSISTED_VERIFIED")
                break
        except sqlite3.OperationalError as e:
            print("waiting for hydrated store:", e, flush=True)
    else:
        print("waiting for unique app store:", len(candidates), flush=True)
    if time.monotonic() >= deadline:
        raise SystemExit("Timed out waiting for two persisted subscriptions and their distinct episodes")
    time.sleep(2)
