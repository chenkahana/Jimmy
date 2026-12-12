#!/usr/bin/env bash
# Run after CK-244 releases hosted priority. Never point this script at a personal Mac.
set -euo pipefail

if [[ ${RUNNER_ENVIRONMENT:-} != github-hosted || ${CK248_APPROVED_HOSTED_SLOT:-} != 1 || $(uname -s) != Darwin ]]; then
  echo "CK-248 proof is held for the approved GitHub-hosted Mac slot." >&2
  exit 64
fi
if [[ $# != 2 || ! $1 =~ ^[0-9a-f]{40}$ ]]; then
  echo "Usage: $0 EXACT_PRODUCT_SHA EVIDENCE_DIR" >&2
  exit 64
fi

tools="$(cd "$(dirname "$0")" && pwd -P)"
repo="$(git -C "$tools" rev-parse --show-toplevel)"
head="$1"
mkdir -p "$2"
evidence="$(cd "$2" && pwd -P)"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/ck248-proof.XXXXXX")"
scratch="$work/src"
mkdir "$scratch"
server_pid="" sim="" recorder_pid=""
cleanup() {
  if [[ -n "$recorder_pid" ]]; then
    kill -INT "$recorder_pid" 2>/dev/null || true
    wait "$recorder_pid" || true
  fi
  if [[ -n "$sim" ]]; then
    xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
    xcrun simctl delete "$sim" >/dev/null 2>&1 || true
  fi
  if [[ -n "$server_pid" ]]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

git -C "$repo" cat-file -e "$head:Packages/JimmyKit/Sources/JimmyKit/Store/Store+PreviewQueue.swift"
git -C "$repo" archive "$head" | tar -xf - -C "$scratch"
printf 'product=%s\nharness=%s\n' "$head" "$(git -C "$repo" rev-parse HEAD)" > "$evidence/sources.txt"

python3 -u "$tools/serve.py" --port-file "$work/port" >"$evidence/http.jsonl" 2>"$evidence/server.log" &
server_pid=$!
for _ in $(seq 1 50); do
  [[ -s "$work/port" ]] && break
  kill -0 "$server_pid"
  sleep 0.2
done
test -s "$work/port"
python3 "$tools/install.py" "$scratch" "$(cat "$work/port")"

shopt -s nullglob
xcodes=(/Applications/Xcode_27*.app)
(("${#xcodes[@]}" > 0)) || { echo "No Xcode 27 application on the approved runner" >&2; exit 69; }
developer="$(printf '%s\n' "${xcodes[@]}" | sort -V | tail -1)"
test -d "$developer/Contents/Developer"
export DEVELOPER_DIR="$developer/Contents/Developer"
export NSUnbufferedIO=YES
xcodebuild -version | tee "$evidence/xcode-version.txt"
command -v xcodegen >/dev/null
xcrun simctl list devices available -j > "$evidence/simulators.json"

template="$(jq -r '
  [.devices | to_entries[] | select(.key|contains("SimRuntime.iOS-27-")) | .value[]
    | select(.isAvailable and (.name|startswith("iPhone")))]
  | ((map(select(.name=="iPhone 17 Pro")) + .)[0]).udid // empty' "$evidence/simulators.json")"
test -n "$template"
sim="$(xcrun simctl clone "$template" "CK248 hosted proof")"
printf 'simulator=%s\n' "$sim" >> "$evidence/sources.txt"
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b

cd "$scratch"
xcodegen generate --quiet
args=(-project Jimmy.xcodeproj -scheme CK248Proof -configuration Release -destination "id=$sim"
      -parallel-testing-enabled NO -derivedDataPath "$work/derived"
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
xcodebuild "${args[@]}" build-for-testing 2>&1 | tee "$evidence/xcode-build.log"

xcrun simctl io "$sim" recordVideo --codec h264 --force "$evidence/native.mp4" >"$evidence/recorder.log" 2>&1 &
recorder_pid=$!
sleep 1
test_rc=0
xcodebuild "${args[@]}" test-without-building -only-testing:CK248ProofUITests/CK248ProofUITests/testCopiedV26PreviewAddRelaunchAndNativeQueuePlay -resultBundlePath "$evidence/ck248.xcresult" 2>&1 | tee "$evidence/xcode-test.log" || test_rc=$?
kill -INT "$recorder_pid" 2>/dev/null || true
wait "$recorder_pid" || true
recorder_pid=""
if [[ -d "$evidence/ck248.xcresult" ]]; then
  xcrun xcresulttool export attachments --path "$evidence/ck248.xcresult"     --output-path "$evidence/attachments" >"$evidence/attachments-export.log" 2>&1 || true
fi
container="$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data 2>/dev/null || true)"
if [[ -n "$container" ]]; then
  mkdir -p "$evidence/raw-fixture"
  # An ephemeral cloned simulator contains only CK-248's synthetic database. Preserve original
  # database and SQLite sidecars on a failed run as debugging evidence; no user data are copied.
  for source in "$container"/Documents/CK248-*/*.sqlite*; do
    if [[ -f "$source" ]]; then cp -p "$source" "$evidence/raw-fixture/"; fi
  done
fi
[[ "$test_rc" -eq 0 ]] || exit "$test_rc"
test -s "$evidence/native.mp4"
test -n "$container"
python3 "$tools/verify.py" "$container" "$evidence" | tee "$evidence/verdict.txt"
