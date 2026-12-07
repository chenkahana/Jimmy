from pathlib import Path
import sqlite3
import sys

root = Path(sys.argv[1]).resolve(strict=True)
candidates = [p for p in root.rglob("jimmy.db") if p.is_file()]
assert len(candidates) == 1, f"Expected one installed Jimmy store in this simulator, found {candidates!r}"
path = candidates[0]
print("store:", path.relative_to(root), "wal:", path.with_name(path.name + "-wal").exists())
db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
db.execute("PRAGMA query_only = ON")
rows = db.execute("""
  SELECT e.title, COALESCE(p.isFinished, 0), COALESCE(p.position, 0), q.position
  FROM episodes AS e JOIN podcasts AS s ON s.id=e.podcastID
  LEFT JOIN progress AS p ON p.episodeID=e.id
  LEFT JOIN queue AS q ON q.episodeID=e.id
  WHERE s.title = 'QA Apple History Orchard'
  ORDER BY e.title
""").fetchall()
queue = db.execute("SELECT e.title FROM queue q JOIN episodes e ON e.id=q.episodeID ORDER BY q.position").fetchall()
print("rows:", rows)
print("queue:", queue)
assert [x[0] for x in rows] == ["QA Finished Episode", "QA Resume Episode", "QA Untouched Episode"], rows
finished, resume, untouched = rows
assert finished[1] == 1 and finished[3] is None, finished
assert resume[1] == 0 and abs(resume[2] - 47) < 0.01 and resume[3] is not None, resume
assert untouched[1:] == (0, 0, None), untouched
assert queue == [("QA Resume Episode",)], queue
print("QA_NATIVE_HISTORY_PERSISTED_VERIFIED")
