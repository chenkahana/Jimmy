#!/usr/bin/env python3
"""Corroborate the native test's checkpoints with independent on-disk/HTTP evidence."""
import argparse
import json
from pathlib import Path
import re
import sqlite3

a = argparse.ArgumentParser()
a.add_argument("container", type=Path)
a.add_argument("evidence", type=Path)
args = a.parse_args()
work = args.evidence
test_log = (work / "xcode-test.log").read_text(errors="replace")
for item in work.glob("attachments/**/*"):
    if item.is_file() and item.stat().st_size < 12_000:
        test_log += "\n" + item.read_text(errors="replace")

def checkpoint_id(marker):
    ids = {match.upper() for match in re.findall(rf"CK248 {marker} ([A-F0-9-]{{36}})", test_log, flags=re.I)}
    assert len(ids) == 1, (marker, ids)
    return ids.pop()

case_id = checkpoint_id("CASE")
retained = checkpoint_id("APPENDED")
for match in ("RELAUNCHED", "NATIVE_PLAY_ADVANCED", "REMOVE_UNDO", "FOLLOWED_SAME_ID"):
    assert checkpoint_id(match) == retained, match
assert "CK248 EXPLICIT_FOLLOW_TAP" in test_log
loc = args.container / "Documents" / f"CK248-{case_id}"

def snapshot(name):
    assert (loc / name).is_file(), loc / name
    source = sqlite3.connect((loc / name).as_uri() + "?mode=ro", uri=True)
    target = sqlite3.connect(work / name)
    source.backup(target)
    source.close()
    assert target.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    return target

with snapshot("untouched-v26.sqlite") as original, snapshot("working.sqlite") as actual:
    latest = lambda db: db.execute("SELECT identifier FROM grdb_migrations ORDER BY rowid DESC LIMIT 1").fetchone()
    assert latest(original) == ("v26_audio_analysis",), latest(original)
    assert latest(actual) == ("v27_queue_retention",), latest(actual)
    q = lambda db: db.execute("SELECT e.title,e.id,e.audioURL FROM queue q JOIN episodes e ON e.id=q.episodeID ORDER BY q.position").fetchall()
    assert [row[0] for row in q(original)] == ["CK248 A1", "CK248 A2"]
    queue = q(actual)
    assert [row[0] for row in queue] == ["CK248 A1", "CK248 C1", "CK248 A2"]
    assert queue[1][1].upper() == retained and queue[1][1] != queue[0][1] and queue[1][2] == queue[0][2], queue
    assert actual.execute("SELECT COUNT(*) FROM queue_retained_episodes").fetchone() == (1,)
    assert actual.execute("SELECT COUNT(*) FROM queue_only_sources").fetchone() == (0,)
    assert actual.execute("SELECT COUNT(*) FROM podcasts").fetchone() == (2,)
    assert actual.execute("SELECT COUNT(*) FROM downloads").fetchone() == (0,)

requests = [json.loads(l) for l in (work / "http.jsonl").read_text().splitlines()]
assert all(r["path"] in {"/unfollowed.xml", "/same.wav"} for r in requests), requests
assert sum(r["path"] == "/unfollowed.xml" and r["method"] == "GET" and r["status"] == 200 for r in requests) == 3, requests
assert any(r["path"] == "/same.wav" and r["method"] == "GET" and r["status"] in {200, 206} for r in requests), requests
print(f"CK248 VERIFIED {retained}: A1 playing unchanged on append, C1 relaunch playback, Remove/Undo, later Follow, one retained ID; real v26 copy and loopback audio corroborated.")
