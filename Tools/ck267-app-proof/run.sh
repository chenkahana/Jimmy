#!/usr/bin/env bash
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && $(uname -s) == Darwin ]]
source_sha=09ec233f3790c23bf665a25063bf744a43f203d3
base_sha=9c8fd900e0a0c1796c738810345e100da5722149
[[ $(git rev-parse HEAD^) == "$source_sha" ]]
[[ -z $(git diff --name-only HEAD^ HEAD | grep -vE '^([.]github/workflows/ci[.]yml|Tools/ck267-app-proof/)') ]]
work=$(mktemp -d "$RUNNER_TEMP/ck267-app.XXXXXXXX"); sim=''
trap 'if [[ -n "$sim" ]]; then xcrun simctl shutdown "$sim" > "$work/shutdown.log" 2>&1 || true; xcrun simctl delete "$sim" > "$work/delete.log" 2>&1 || true; fi; rm -rf "$work"' EXIT
here="$PWD/Tools/ck267-app-proof"
export DEVELOPER_DIR="$(find /Applications -maxdepth 1 -name 'Xcode_27*.app' | sort -V | tail -1)/Contents/Developer"
xcodebuild -version
command -v xcodegen || brew install xcodegen
mkdir "$work/app"
git archive "$source_sha" | tar -xf - -C "$work/app"
cd "$work/app"
python3 "$here/install.py"
cp "$here/CK267Probe.swift" Jimmy/Views/
cp "$here/CK267DiscoverProbe.swift" JimmyUITests/
cp "$here/project.proof.yml" .
xcodegen generate --spec project.proof.yml
runtime=$(xcrun simctl list runtimes -j | jq -r '[.runtimes[]|select(.isAvailable and (.identifier|contains("SimRuntime.iOS-27-")))][-1].identifier // empty')
device=$(xcrun simctl list devicetypes -j | jq -r '[.devicetypes[]|select(.name == "iPhone 17")][0].identifier // empty')
[[ -n "$runtime" && -n "$device" ]]
printf 'product=%s base=%s runtime=%s device=%s\n' "$source_sha" "$base_sha" "$runtime" "$device"
sim=$(xcrun simctl create 'Jimmy CK-267 disposable app proof' "$device" "$runtime")
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
# Keep the sanitized result summary even when XCTest exits nonzero. No raw bundle leaves the runner.
set +e
NSUnbufferedIO=YES xcodebuild -project Jimmy.xcodeproj -scheme JimmyCK267Proof -destination "platform=iOS Simulator,id=$sim" \
  -parallel-testing-enabled NO -only-testing:JimmyCK267UITests/CK267DiscoverProbe \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO -resultBundlePath "$work/ck267.xcresult" test > "$work/test.log" 2>&1
xcode_status=$?
set -e
printf 'CK267_XCODEBUILD_EXIT=%s\n' "$xcode_status"
grep -Eo 'CK267_CHECKPOINT_[A-Z_]+|CK267_NATIVE_SWIPE_SCROLL_PAGE_CONTROL_AX_PASS|CK267_ACTUAL_REDUCE_MOTION_PAGING_PASS' "$work/test.log" | sort -u || true
if [[ ! -d "$work/ck267.xcresult" ]]; then
  echo CK267_RESULT_BUNDLE_MISSING
  exit 1
fi
if ! xcrun xcresulttool get test-results summary --path "$work/ck267.xcresult" > "$work/summary.json" 2> "$work/summary-error.log"; then
  echo CK267_RESULT_SUMMARY_UNAVAILABLE
  exit 1
fi
if ! jq -e -f "$here/sanitized-summary.jq" "$work/summary.json"; then
  echo CK267_RESULT_SUMMARY_MALFORMED
  exit 1
fi
[[ "$xcode_status" == 0 ]]
jq -e '.passedTests == 1 and .failedTests == 0 and .skippedTests == 0' "$work/summary.json"
