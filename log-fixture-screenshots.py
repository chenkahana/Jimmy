"""Put bounded disposable fixture screenshots in the job log, not billable Actions artifact storage."""
import base64, hashlib, json, os, pathlib, subprocess, sys, tempfile

if os.environ.get('GITHUB_REPOSITORY') != 'chenkahana/Jimmy':
    raise SystemExit('No evidence in a different repository')
phase, folder = sys.argv[1], pathlib.Path(sys.argv[2])
assert phase in ('stock', 'candidate')
manifest = folder / 'manifest.json'
if manifest.is_file() and manifest.stat().st_size <= 50_000:
    print('JIMMY_FIXTURE_SCREENSHOT_MANIFEST ' + phase + ' ' + json.dumps(json.loads(manifest.read_text()), separators=(',', ':')))
with tempfile.TemporaryDirectory() as tmp:
    count = 0
    for file in sorted(folder.glob('*.png')):
        if count == 4:
            break
        out = pathlib.Path(tmp) / 'shot.jpg'
        subprocess.run(['sips', '-Z', '1100', '-s', 'format', 'jpeg', '-s', 'formatOptions', '72', str(file), '--out', str(out)],
                       check=True, capture_output=True)
        jpg = out.read_bytes()
        assert len(jpg) <= 200_000, 'Screenshot evidence exceeds log limit'
        sha = hashlib.sha256(jpg).hexdigest()
        print(f'JIMMY_FIXTURE_SCREENSHOT {phase} {count} {sha} {len(jpg)}')
        encoded = base64.b64encode(jpg).decode('ascii')
        for index in range(0, len(encoded), 960):
            print(f'JIMMY_FIXTURE_SCREENSHOT_CHUNK {phase} {count} {index // 960} {encoded[index:index + 960]}')
        count += 1
