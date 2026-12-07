from pathlib import Path
import sqlite3
import sys

db = sqlite3.connect(Path(sys.argv[1]).resolve().as_uri() + "?mode=ro", uri=True)
rows = db.execute("""
  SELECT e.title, COALESCE(p.isFinished, 0), COALESCE(p.position, 0), q.position
  FROM episodes AS e
  LEFT JOIN progress AS p ON p.episodeID=e.id
  LEFT JOIN queue AS q ON q.episodeID=e.id
  WHERE e.title IN ('QA Finished Episode','QA Resume Episode','QA Untouched Episode')
  ORDER BY e.title
""").fetchall()
for row in rows:
    print(row)
assert rows == [
    ('QA Finished Episode', 1, 0, None),
    ('QA Resume Episode', 0, 47, 1),
    ('QA Untouched Episode', 0, 0, None),
], "Native import did not persist the expected played, resume and untouched queue states"
