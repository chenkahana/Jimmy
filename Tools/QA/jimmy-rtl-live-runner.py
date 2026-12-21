#!/usr/bin/env python3
"""Supervise this single hosted XCTest, and retain its native PNGs while it is alive."""
from pathlib import Path
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from uuid import uuid4

proof = Path(sys.argv[1])
proof.mkdir(parents=True, exist_ok=True)
cmd = sys.argv[2:]
token = str(uuid4()).upper()
env = dict(os.environ, TEST_RUNNER_JIMMY_RTL_EVIDENCE_TOKEN=token)
roots = (Path.home() / 'Library/Developer/CoreSimulator/Devices').resolve()
allowed = re.compile(r'(?:queue-0[01]|expanded-0[0-9])\.png|progress\.txt')
marker = re.compile(rb'JIMMY_RTL_EVIDENCE_DIR ([^\n\r]+)')
launch = time.monotonic()
wall_start = time.time()
selected = time_of_launch = None
child = None
first = None
dirs = set()
freshness = {}
saw_completed = False
stop = None


def collect(new):
    global first, saw_completed
    directs = [p for p in roots.glob('*/data/Containers/Data/Application/*/tmp/jimmy-rtl-live-*')
               if p.name.lower() == 'jimmy-rtl-live-' + token.lower() or p.stat().st_mtime >= wall_start - 2]
    for match in marker.finditer(new):
        path = Path(os.fsdecode(match.group(1))).resolve()
        if path.is_relative_to(roots) and path.name.startswith('jimmy-rtl-live-'):
            dirs.add(path)
    dirs.update(p.resolve() for p in directs)
    exact = {p for p in dirs if p.name.lower() == 'jimmy-rtl-live-' + token.lower()}
    usable = exact or dirs
    if len(usable) != 1:
        return
    folder, = usable
    if not folder.is_dir():
        return
    for f in folder.iterdir():
        if not allowed.fullmatch(f.name) or f.is_symlink() or not f.is_file():
            continue
        info = f.stat()
        if info.st_size < 1 or freshness.get(f.name) == info.st_mtime_ns:
            continue
        if f.suffix == '.png':
            with f.open('rb') as h:
                if h.read(8) != bytes.fromhex('89504e470d0a1a0a'):
                    continue
            if first is None:
                first = dict(file=f.name, seconds_after_start=round(time.monotonic()-launch,3), xcode_was_running=child.poll() is None)
                (proof/'first-copy.json').write_text(json.dumps(first) + '\n')
                print(f'First native PNG copied during XCTest: {first}', flush=True)
        tmp = proof / (f.name + '.copying')
        shutil.copyfile(f, tmp)
        tmp.replace(proof / f.name)
        freshness[f.name] = info.st_mtime_ns
    observed = proof / 'progress.txt'
    if observed.exists():
        saw_completed = 'All visual samples saved before teardown' in observed.read_text(errors='replace')


def terminate_group():
    for how, seconds in ((signal.SIGINT, 25), (signal.SIGTERM, 10), (signal.SIGKILL, 3)):
        if child.poll() is not None:
            return
        try:
            os.killpg(child.pid, how)
            child.wait(timeout=seconds)
        except ProcessLookupError:
            return
        except subprocess.TimeoutExpired:
            continue

log = proof / 'xctest.log'
with log.open('wb') as stdout, log.open('rb') as reader:
    child = subprocess.Popen(cmd, env=env, stdout=stdout, stderr=subprocess.STDOUT, start_new_session=True)
    buffer = b''
    while child.poll() is None:
        new = reader.read()
        buffer = (buffer[-1000:] + new)[-200000:]
        try:
            collect(buffer)
        except (FileNotFoundError, PermissionError):
            pass  # A cloned simulator may create or remove an unrelated folder between reads.
        now = time.monotonic()
        if b"Test Case '-[JimmyQueueUITests.JimmyRTLTitleComparisonTests testSafeTitleViewport]' started" in buffer and selected is None:
            selected = now
            print('One-case XCTest started; separate app-automation budget begins.', flush=True)
        if (b'App launch and automation returned' in buffer or (proof / 'progress.txt').exists() and
                'App launch and automation returned' in (proof / 'progress.txt').read_text(errors='replace')) and time_of_launch is None:
            time_of_launch = now
            print('App automation returned; separate interaction budget begins.', flush=True)
        if selected is None and now-launch > 780:
            stop = 'Xcode build and XCTest bootstrap exceeded 13 minutes before the named test'
        elif selected is not None and time_of_launch is None and now-selected > 600:
            stop = 'App automation startup exceeded 10 minutes after the test began'
        elif time_of_launch is not None and now-time_of_launch > 165:
            stop = 'Interaction or teardown exceeded 165 seconds after app automation started'
        if stop:
            print(stop, flush=True)
            terminate_group()
            break
        time.sleep(0.75)
    try:
        collect(buffer[-1000:] + reader.read())
    except (FileNotFoundError, PermissionError):
        pass
status = child.poll()
summary = dict(exit=status, stop=stop, selected_after=round(selected-launch,3) if selected else None,
               automation_after=round(time_of_launch-launch,3) if time_of_launch else None,
               first_png=first, all_visual_samples=saw_completed, files=sorted(freshness))
(proof / 'watcher.json').write_text(json.dumps(summary, indent=2) + '\n')
print(json.dumps(summary), flush=True)
print('\n'.join(log.read_text(errors='replace').splitlines()[-24:]), flush=True)
if status != 0 or not saw_completed or len(list(proof.glob('*.png'))) != 12:
    sys.exit(1)
