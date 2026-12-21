#!/usr/bin/env python3
"""Keep full native Queue results as they happen, without waiting for a video or XCResult export."""
import json
from pathlib import Path
import re
import subprocess
import sys

proof = Path(sys.argv[1]); proof.mkdir(parents=True, exist_ok=True)
source = Path(sys.argv[2]).read_text()
methods = sorted(set(re.findall(r'^\s*func (test\w+)\s*\(', source, re.M)))
if not methods:
    sys.exit('No Queue XCTest methods found in the target source')
case_line = re.compile(r"Test Case '[-+]\[(?:\w+\.)?QueueInteractionTests (test\w+)\]' (started|passed|failed|skipped)\b")
assertion = re.compile(r'(?:\.swift:\d+[^\n]*:\s*error:.*(?:QueueInteractionTests|XCTAssert|XCTUnwrap)|\b(?:XCTAssert\w*|XCTUnwrap|XCTFail) failed\b)',re.I)
record = dict(expected=methods, tests={}, first_assertion=None, xcode_exit=None, gate_passed=False)


def persist():
    pending = proof/'receipt.pending'
    pending.write_text(json.dumps(record, indent=2) + '\n')
    pending.replace(proof/'receipt.json')


persist()
child = subprocess.Popen(sys.argv[3:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', bufsize=1)
active = None
recent = []
with (proof/'xctest.log').open('w', buffering=1) as log:
    for line in child.stdout:
        log.write(line)
        value = line.rstrip()
        recent = (recent + [value])[-45:]
        match = case_line.search(value)
        if match:
            name, result = match.groups()
            state = record['tests'].setdefault(name, {'started':0, 'terminal':[]})
            if result=='started':
                active = name
                state['started'] += 1
            else:
                state['terminal'].append(result)
            print(value, flush=True)
            persist()
        if record['first_assertion'] is None and active and assertion.search(value):
            record['first_assertion'] = {'test':active, 'line':value}
            (proof/'first-failure.txt').write_text(value+'\n')
            print(value, flush=True)
            persist()
exit_code = child.wait()
record['xcode_exit'] = exit_code
record['gate_passed'] = exit_code == 0 and set(methods)==set(record['tests']) and all(
    outcome['started']==1 and outcome['terminal']==['passed'] for outcome in record['tests'].values())
persist()
print(json.dumps(record),flush=True)
if not record['gate_passed']:
    print('\n'.join(recent),flush=True)
    sys.exit(exit_code if 1<=exit_code<=125 else 1)
