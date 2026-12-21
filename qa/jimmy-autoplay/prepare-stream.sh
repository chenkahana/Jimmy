#!/bin/bash
set -euo pipefail
mkdir -p evidence/stream
D="$(mktemp -d)"
export D
python3 - <<'PY'
import math, os, pathlib, struct, wave
root = pathlib.Path(os.environ['D'])
for label, seconds, hz in [('first', 26, 309), ('second', 120, 508), ('third', 75, 625)]:
    one = struct.pack('<' + 'h'*44100, *(round(1000 * math.sin(2*math.pi*hz*i/44100)) for i in range(44100)))
    with wave.open(str(root/(label+'.wav')), 'wb') as clip:
        clip.setparams((1, 2, 44100, 0, 'NONE', 'not compressed'))
        clip.writeframes(one * seconds)
PY
for f in first second third; do
  afconvert -f m4af -d aac "$D/$f.wav" "$D/$f.m4a"
done
cat > "$D/ca.cnf" <<'CA'
[req]
distinguished_name=dn
x509_extensions=ca
prompt=no
[dn]
CN=Jimmy Simulator Fixture Root
[ca]
basicConstraints=critical,CA:true
keyUsage=critical,keyCertSign,cRLSign
CA
printf '%s\n' 'subjectAltName=DNS:localhost,IP:127.0.0.1' 'extendedKeyUsage=serverAuth' 'basicConstraints=CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' > "$D/leaf.ext"
openssl req -new -x509 -newkey rsa:2048 -nodes -days 2 -config "$D/ca.cnf" -keyout "$D/ca.key" -out "$D/ca.pem" 2> "$D/ca.log"
openssl req -newkey rsa:2048 -nodes -subj '/CN=localhost' -keyout "$D/leaf.key" -out "$D/leaf.csr" 2> "$D/leaf.log"
openssl x509 -req -sha256 -in "$D/leaf.csr" -CA "$D/ca.pem" -CAkey "$D/ca.key" -CAcreateserial -days 2 -extfile "$D/leaf.ext" -out "$D/leaf.pem"
PYTHONUNBUFFERED=1 python3 -u qa/jimmy-autoplay/serve-stream.py "$D" > evidence/stream/access.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$D"' EXIT
ready=0
for attempt in {1..55}; do
  if grep -Fq FIXTURE_READY evidence/stream/access.log; then ready=1; break; fi
  if ! kill -0 "$server"; then break; fi
  sleep 1
done
cat evidence/stream/access.log
test "$ready" = 1
curl -fsS --max-time 10 --noproxy '*' --cacert "$D/ca.pem" 'https://127.0.0.1:18759/health'
sim=$(xcrun simctl list devices available -j | jq -er '[.devices | to_entries[] | select(.key | endswith("iOS-27-2")) | .value[] | select(.name=="iPhone 18 Pro")][0].udid')
xcrun simctl bootstatus "$sim" -b
xcrun simctl keychain "$sim" add-root-cert "$D/ca.pem"
xcodebuild -project Jimmy.xcodeproj -scheme JimmyQueueUI -destination "platform=iOS Simulator,id=$sim" \
  -parallel-testing-enabled NO -only-testing:JimmyQueueUITests/NaturalQueueEndTests/testStreamedNaturalEndWithVerifiablyLockedSimulator \
  -resultBundlePath "$PWD/NaturalQueueEnd.xcresult" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test \
  2>&1 | tee evidence/xcodebuild.log
python3 - <<'PY'
from pathlib import Path
import re
out = Path('evidence/xcodebuild.log').read_text()
locked, unlocked = [float(re.search(pattern+r' (\d+(?:\.\d+)?)', out)[1]) for pattern in ('JIMMY_PROOF_LOCKED_AT','JIMMY_PROOF_UNLOCKED_AT')]
access = Path('evidence/stream/access.log').read_text()
first, second = [[float(x) for x in re.findall(r'^(\d+(?:\.\d+)?) MEDIA GET /'+n+r'\.m4a ', access, re.M)] for n in ('first','second')]
next_request = [float(x) for x in re.findall(r'^(\d+(?:\.\d+)?) NEXT_REQUEST ', access, re.M)]
assert first and second and next_request and first[0] < locked < next_request[0] < second[0] < unlocked, (first, locked, next_request, second, unlocked)
assert second[0] - next_request[0] >= 5.9, (next_request, second)
read_at, reading = map(float, re.search(r'JIMMY_PROOF_NEXT_READ (\d+(?:\.\d+)?) (\d+)', out).groups())
# Even a 1x stream that played from its first received byte could not accrue this position
# starting at zero. The UI test independently subtracts the saved 24s to prove playback in lock.
assert reading > read_at - second[0] + 12, (read_at, reading, second)
print(f'JIMMY_STREAM_RESUME_PROOF read_position={reading:.0f} seconds_since_first_next_response={read_at-second[0]:.3f}')
print(f'JIMMY_STREAM_PROOF first_tls_get_before_lock=true cold_next_request_and_response_while_locked=true locked_before_next_get_seconds={next_request[0]-locked:.3f} next_response_delay_seconds={second[0]-next_request[0]:.3f}')
PY
