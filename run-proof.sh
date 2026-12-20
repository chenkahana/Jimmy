#!/usr/bin/env bash
set -euo pipefail
umask 077
# Use only on a pre-authorized, fresh macOS runner with iOS 27, XcodeGen and Python 3.
# Arguments are an exact public product source checkout, local RSS bytes, target GUID, and output directory.
[[ $# == 4 || $# == 5 ]]
mode=${5:-candidate}
[[ "$mode" == candidate || "$mode" == stock ]]
source_dir=$(cd "$1" && pwd -P)
fixture=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")
target_guid=$3
out=$(mkdir -p "$4" && cd "$4" && pwd -P)
product_sha=$(git -C "$source_dir" rev-parse HEAD)
harness=$(cd "$(dirname "$0")" && pwd -P)
[[ -z "$(git -C "$source_dir" status --porcelain)" ]]
command -v xcodegen
xcodebuild -version > "$out/xcode.txt"
xcrun simctl list runtimes available -j > "$out/runtimes.json"
runtime=$(python3 - "$out/runtimes.json" <<'PY'
import json,sys
items=json.load(open(sys.argv[1]))['runtimes']
items=[i for i in items if i['isAvailable'] and i['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-27')]
assert items, 'No iOS 27 runtime'
print(max(items,key=lambda i: tuple(map(int,i['version'].split('.'))))['identifier'])
PY
)
qa_dir=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/jimmy-proof.XXXXXXXX")
uid=''
cleanup() {
  if [[ -n "$uid" ]]; then
    xcrun simctl shutdown "$uid" || true
    xcrun simctl delete "$uid" || true
  fi
  rm -rf "$qa_dir"
}
trap cleanup EXIT
/usr/bin/git -c advice.detachedHead=false clone --quiet --no-hardlinks "$source_dir" "$qa_dir/product"
cd "$qa_dir/product"
git -c advice.detachedHead=false checkout --quiet --detach "$product_sha"
printf '%s\n' "$product_sha" > "$out/product-head.txt"
printf '%s\n' "$runtime" > "$out/simulator-runtime.txt"
python3 "$harness/prepare.py" "$PWD" "$harness" "$fixture" "$target_guid" > "$out/fixture.json"
uuid_name="Jimmy-Disposable-Proof-$(uuidgen)"
uid=$(xcrun simctl create "$uuid_name" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max "$runtime")
xcrun simctl boot "$uid"
xcrun simctl bootstatus "$uid" -b
xcodegen generate --quiet
filters=()
if [[ "$mode" == stock ]]; then
  filters+=('-only-testing:ExactFeedRefreshUITests/ExactFeedRefreshUITests/testLibraryPullToRefreshShowsTheNewEpisodeOnTheFollowedShow')
fi
status=0
xcodebuild -project Jimmy.xcodeproj -scheme ExactFeedRefreshProof -configuration Debug \
  -destination "platform=iOS Simulator,id=$uid" -derivedDataPath "$qa_dir/derived" \
  -parallel-testing-enabled NO -resultBundlePath "$out/ExactFeedRefresh.xcresult" \
  ${filters[@]+"${filters[@]}"} CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test > "$out/xcodebuild.log" 2>&1 || status=$?
if [[ -d "$out/ExactFeedRefresh.xcresult" ]]; then
  xcrun xcresulttool get test-results summary --path "$out/ExactFeedRefresh.xcresult" > "$out/summary.json" || true
  xcrun xcresulttool export attachments --path "$out/ExactFeedRefresh.xcresult" --output-path "$out/screenshots" || true
fi
exit "$status"
