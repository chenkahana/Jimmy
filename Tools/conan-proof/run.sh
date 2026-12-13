#!/bin/bash
set -euo pipefail
set +x
base=22380364754448429d546a53c443edc24b25d274
[[ "${GITHUB_REF:-}" == refs/heads/qa/jimmy-conan-main223803-clone && "${GITHUB_EVENT_NAME:-}" == workflow_dispatch ]]
[[ "$(git rev-parse HEAD)" == "${GITHUB_SHA:?}" && "$(git rev-parse HEAD^)" == "$base" ]]
product_path=Packages/JimmyKit/Sources/JimmyKit
for file in "$product_path/Feed/FeedIDs.swift" "$product_path/Store/Store+Library.swift"; do
  git diff --exit-code "$base" -- "$file"
done
scratch=$(mktemp -d "${RUNNER_TEMP:?}/conan-proof.XXXXXXXX")
sim=''
cleanup() {
  if [[ -n "$sim" ]]; then
    xcrun simctl shutdown "$sim" >"$scratch/shutdown.log" 2>&1 || true
    xcrun simctl delete "$sim" >"$scratch/delete.log" 2>&1 || true
  fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
shopt -s nullglob
xcodes=(/Applications/Xcode_27*.app)
[[ ${#xcodes[@]} -gt 0 ]] || { echo 'CONAN_CI stage=xcode-selection status=failed'; exit 1; }
export DEVELOPER_DIR="${xcodes[${#xcodes[@]}-1]}/Contents/Developer"
if ! command -v xcodegen >"$scratch/preflight.log" 2>&1; then
  if ! brew install xcodegen >"$scratch/xcodegen-install.log" 2>&1 ||
     ! command -v xcodegen >>"$scratch/preflight.log" 2>&1; then
    echo 'CONAN_CI stage=xcodegen-install status=failed'
    exit 1
  fi
fi
if xcrun simctl list runtimes --json >"$scratch/runtimes.json" 2>"$scratch/runtime-list.log"; then :; else
  rc=$?; printf 'CONAN_CI stage=runtime-list status=failed rc=%d\n' "$rc"; exit "$rc"
fi
if platform=$(python3 - "$scratch/runtimes.json" 2>"$scratch/runtime-select.log" <<'PY'
import json,sys
r = [x for x in json.load(open(sys.argv[1]))['runtimes'] if x.get('isAvailable') and x['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-27')]
if not r:
    sys.exit(1)
print(max(r, key=lambda x: tuple(map(int,x['version'].split('.'))))['identifier'])
PY
 ); then :; else
  rc=$?; printf 'CONAN_CI stage=runtime-select status=failed rc=%d\n' "$rc"; exit "$rc"
fi
if xcrun simctl list devices available --json >"$scratch/devices.json" 2>"$scratch/devices.log"; then :; else
  rc=$?; printf 'CONAN_CI stage=template-list status=failed rc=%d\n' "$rc"; exit "$rc"
fi
if template=$(python3 Tools/conan-proof/select-template.py "$scratch/devices.json" "$platform" 2>"$scratch/template.log"); then :; else
  rc=$?; printf 'CONAN_CI stage=clean-shutdown-template status=unavailable rc=%d\n' "$rc"; exit "$rc"
fi
if candidate_sim=$(xcrun simctl clone "$template" "Jimmy Conan proof ${GITHUB_RUN_ID:?}" 2>"$scratch/clone.log"); then :; else
  rc=$?; printf 'CONAN_CI stage=sim-clone status=failed rc=%d\n' "$rc"; exit "$rc"
fi
if xcrun simctl list devices available --json >"$scratch/after-clone.json" 2>"$scratch/after-clone.log" &&
   python3 Tools/conan-proof/select-template.py "$scratch/after-clone.json" "$platform" "$template" "$candidate_sim" "$scratch/devices.json" "Jimmy Conan proof ${GITHUB_RUN_ID:?}" 2>"$scratch/clone-verify.log"; then :; else
  echo 'CONAN_CI stage=clone-isolation status=failed'; exit 1
fi
sim=$candidate_sim
# Erase only the verified new clone, never its template, before the first boot.
if xcrun simctl erase "$sim" >"$scratch/erase.log" 2>&1; then :; else
  rc=$?; printf 'CONAN_CI stage=clone-erase status=failed rc=%d\n' "$rc"; exit "$rc"
fi
printf 'CONAN_CI stage=isolated-clean-clone status=passed\n'
if xcrun simctl boot "$sim" >"$scratch/boot.log" 2>&1; then :; else
  rc=$?; printf 'CONAN_CI stage=sim-boot status=failed rc=%d\n' "$rc"; exit "$rc"
fi
if xcrun simctl bootstatus "$sim" -b >>"$scratch/boot.log" 2>&1; then :; else
  rc=$?; printf 'CONAN_CI stage=sim-boot-wait status=failed rc=%d\n' "$rc"; exit "$rc"
fi
printf 'CONAN_CI stage=sim-ready status=passed\n'
xcodegen generate >"$scratch/generate.log" 2>&1 || { echo 'CONAN_CI stage=xcodegen status=failed'; exit 1; }
# Both legs run serialized on this disposable simulator. No device destination,
# signing, archives, distribution, checkout credentials, or artifact publishing.
run_leg() {
  local mode=$1 expected=$2 rc=0 receipt=''
  printf '%s\n' "$mode" > Tools/conan-proof/conan-proof-mode.txt
  xcodebuild -project Jimmy.xcodeproj -scheme ConanLibraryProof -configuration Debug \
    -sdk iphonesimulator -destination "platform=iOS Simulator,id=$sim" \
    -derivedDataPath "$scratch/derived" -resultBundlePath "$scratch/$mode.xcresult" \
    -parallel-testing-enabled NO -only-testing:ConanLibraryProofUITests/ConanLibraryProofTests/testLibraryShowNativeEpisodeRowsAfterRefreshAndRelaunch \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    DEVELOPMENT_TEAM= test >"$scratch/$mode.log" 2>&1 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    grep -Eq 'Test Case|Test case' "$scratch/$mode.log" && printf 'CONAN_CI mode=%s stage=native-test status=failed\n' "$mode" || printf 'CONAN_CI mode=%s stage=build-or-test-start status=failed\n' "$mode"
    exit 1
  fi
  mkdir -p "$scratch/$mode-attachments"
  xcrun xcresulttool export attachments --path "$scratch/$mode.xcresult" --output-path "$scratch/$mode-attachments" >"$scratch/$mode-export.log" 2>&1 || {
    printf 'CONAN_CI mode=%s stage=attachment-read status=failed\n' "$mode"
    exit 1
  }
  receipt=$(grep -RIl --exclude=manifest.json -- "^CONAN_NATIVE mode=$mode phase=" "$scratch/$mode-attachments" | head -1) || true
  [[ -n "$receipt" && -f "$receipt" ]] || { printf 'CONAN_CI mode=%s stage=receipt-read status=failed\n' "$mode"; exit 1; }
  for phase in seed refresh reopen; do
    local count=$expected
    [[ "$phase" != seed ]] || count=2
    grep -Fxq "CONAN_NATIVE mode=$mode phase=$phase rows=$count queue-and-progress=preserved" "$receipt" || {
      printf 'CONAN_CI mode=%s phase=%s status=receipt-missing\n' "$mode" "$phase"
      exit 1
    }
    printf 'CONAN_CI mode=%s phase=%s rows=%s queue_and_progress=preserved status=passed\n' "$mode" "$phase" "$count"
  done
}
run_leg baseline 4
python3 - "$scratch/v2-product.diff" <<'PYPATCH'
from base64 import decodebytes
from pathlib import Path
import sys
Path(sys.argv[1]).write_bytes(decodebytes(Path('Tools/conan-proof/v2-product.b64').read_bytes()))
PYPATCH
printf '%s  %s\n' "c832f0988f50d637ff1a66ba3f74516cbb95639c3ff5a491d60c01366ed0fd8f" "$scratch/v2-product.diff" | shasum -a 256 -c --status
# Exact v2 product source only; no tests or fixture producer changes between legs.
git apply --check "$scratch/v2-product.diff"
git apply "$scratch/v2-product.diff"
run_leg v2 2
printf 'CONAN_CI product_base=%s simulator=iphone-17-pro visual_inspection=not_run status=passed\n' "$base"
