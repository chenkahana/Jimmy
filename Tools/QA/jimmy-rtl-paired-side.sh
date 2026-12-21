#!/usr/bin/env bash
set -euo pipefail
side=$1
sha=$2
case "$side" in main|candidate) ;; *) exit 64 ;; esac
shared="$RUNNER_TEMP/rtl-shared"
proof="$RUNNER_TEMP/rtl-proof-$side"
work="$RUNNER_TEMP/rtl-source-$side"
mkdir -p "$proof"
cp "$shared/host.txt" "$proof/host.txt"
git worktree add --detach "$work" "$sha"
cp Tools/QA/JimmyRTLTitleComparisonTests.swift "$work/JimmyUITests/QueueInteractionTests.swift"
cd "$work"
test "$(git rev-parse HEAD)" = "$sha"
test "$(git status --porcelain --untracked-files=all)" = ' M JimmyUITests/QueueInteractionTests.swift'
git log -1 --format='%H %T' > "$proof/source.txt"
make project
xcrun simctl list devices available > "$proof/core-simulator.txt"
xcodebuild -project Jimmy.xcodeproj -scheme JimmyQueueUI -showdestinations 2>&1 | tee "$proof/xcode-destinations.txt"
awk '/[Aa]vailable destinations|Destinations compatible/{ok=1;next} /[Ii]neligible destinations|Destinations incompatible/{ok=0} ok && /platform:iOS Simulator/ && /OS:27[.]2([,} ])+/ && /name:[ \t]*iPhone 18 Pro[ \t]*([,}]|$)/ {print;count++} END{exit count!=1}' "$proof/xcode-destinations.txt" > "$proof/destination.txt"
if [[ $side == main ]]; then
  cp "$proof/destination.txt" "$shared/destination.txt"
else
  cmp "$proof/destination.txt" "$shared/destination.txt"
fi
cat "$proof/destination.txt"
# Let Xcode build and manage the named simulator in a single invocation, as the earned preflight did.
python3 "$GITHUB_WORKSPACE/Tools/QA/jimmy-rtl-live-runner.py" "$proof" \
  xcodebuild -project Jimmy.xcodeproj -scheme JimmyQueueUI -derivedDataPath "$RUNNER_TEMP/rtl-derived-$side" \
  -clonedSourcePackagesDirPath "$RUNNER_TEMP/rtl-shared/SourcePackages" \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' \
  -only-testing:JimmyQueueUITests/JimmyRTLTitleComparisonTests/testSafeTitleViewport \
  -resultBundlePath "$RUNNER_TEMP/rtl-$side.xcresult" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
# A route preflight is not a passing test: require the named XCTest completion independently.
grep -E 'Test Case .+testSafeTitleViewport.+passed' "$proof/xctest.log"
