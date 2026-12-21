#!/usr/bin/env python3
"""Keep receipts for both unchanged Theme XCUITests, even if XCTest stalls."""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import threading

proof = Path(sys.argv[1])
proof.mkdir(parents=True, exist_ok=True)
limit = int(sys.argv[2])
expected = ('testActualBundledStockListRenders', 'testPresetsAndCustomThemeOnNativeScreens')
record = dict(expected=expected, tests={}, first_assertion=None, xcode_exit=None,
              timed_out=False, gate_passed=False)
case_line = re.compile(r"Test Case '[-+]\[(?:\w+\.)?ThemePickerTests (test\w+)\]' (started|passed|failed|skipped)\b")
assertion = re.compile(r'(?:ThemePickerTests\.swift:\d+.*:\s*error:|\b(?:XCTAssert\w*|XCTUnwrap|XCTFail) failed\b)', re.I)


def persist():
    pending = proof / 'receipt.pending'
    pending.write_text(json.dumps(record, indent=2) + '\n')
    pending.replace(proof / 'receipt.json')


persist()
if limit <= 0:
    sys.exit('A positive native evidence time limit is required')
child = subprocess.Popen(sys.argv[3:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, errors='replace', bufsize=1, start_new_session=True)
timed_out = threading.Event()


def stop():
    timed_out.set()
    # The enclosing Actions step has a longer limit, so it can still export the receipt.
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


timer = threading.Timer(limit, stop)
timer.start()
active = None
recent = []
try:
    with (proof / 'interaction.log').open('w', buffering=1) as log:
        for line in child.stdout:
            log.write(line)
            value = line.rstrip()
            recent = (recent + [value])[-48:]
            if match := case_line.search(value):
                name, result = match.groups()
                state = record['tests'].setdefault(name, {'started': 0, 'terminal': []})
                if result == 'started':
                    active = name
                    state['started'] += 1
                else:
                    state['terminal'].append(result)
                    if name == active:
                        active = None
                print(value, flush=True)
                persist()
            if record['first_assertion'] is None and active and assertion.search(value):
                record['first_assertion'] = {'test': active, 'line': value}
                (proof / 'first-failure.txt').write_text(value + '\n')
                print(value, flush=True)
                persist()
    record['xcode_exit'] = child.wait()
finally:
    timer.cancel()
    timer.join()
record['timed_out'] = timed_out.is_set()
record['gate_passed'] = not record['timed_out'] and record['xcode_exit'] == 0 and (
    set(expected) == set(record['tests']) and all(
        state['started'] == 1 and state['terminal'] == ['passed'] for state in record['tests'].values()
    )
)
persist()
print(json.dumps(record), flush=True)
if not record['gate_passed']:
    print('\n'.join(recent), flush=True)
    sys.exit(124 if record['timed_out'] else 1)
