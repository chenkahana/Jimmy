#!/bin/bash
set -euo pipefail
export NSUnbufferedIO=YES
test "$RUNNER_ENVIRONMENT" = github-hosted
root="$(pwd)"
out="$RUNNER_TEMP/ck244-evidence"
mkdir -p "$out"
exec > >(tee -a "$out/runner.log") 2>&1
xcode=$(ls -d /Applications/Xcode_27*.app | sort -V | tail -1)
sudo xcode-select -s "$xcode"
xcodebuild -version
command -v xcodegen || brew install xcodegen
template=$(xcrun simctl list devices available -j | jq -r '
    [.devices | to_entries[] | select(.key | contains("SimRuntime.iOS-27-")) | .value[]
    | select(.isAvailable and (.name | startswith("iPhone")))]
    | ((map(select(.name=="iPhone 17 Pro")) + .)[0]).udid // empty')
test -n "$template"
sim=$(xcrun simctl clone "$template" "CK244 Jimmy Proof")
cleanup() { xcrun simctl shutdown "$sim" || true; xcrun simctl delete "$sim" || true; }
trap cleanup EXIT
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
xcrun simctl status_bar "$sim" override --time "9:41" --batteryState unplugged --batteryLevel 100 || true
status=0
for product in baseline candidate; do
    if [ "$product" = baseline ]; then expected="$BASELINE_SHA"; else expected="$CANDIDATE_SHA"; fi
    dir="$RUNNER_TEMP/$product"
    git worktree add --detach "$dir" "$expected"
    pushd "$dir"
    test "$(git rev-parse HEAD)" = "$expected"
    printf '%s %s\n' "$product" "$expected" | tee -a "$out/sources.txt"
    python3 "$root/ck244-proof/install.py" "$root/ck244-proof"
    xcodegen generate --quiet
    dd="$RUNNER_TEMP/ck244-derived"
    args=(-project Jimmy.xcodeproj -scheme CK244Proof -configuration Release -destination "id=$sim"
          -parallel-testing-enabled NO -derivedDataPath "$dd" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
    xcodebuild "${args[@]}" build-for-testing > "$out/$product-build.log" 2>&1 || {
        tail -150 "$out/$product-build.log"
        exit 1
    }
    log_start=$(date "+%Y-%m-%d %H:%M:%S")
    for case in Handoff FirstPlay Rapid InvalidAnchor ReduceMotion; do
        name="$product-$case"
        xcrun simctl io "$sim" recordVideo --codec=h264 --force "$out/$name.mp4" < /dev/null > "$out/$name-recorder.log" 2>&1 &
        rec=$!
        xcodebuild "${args[@]}" test-without-building "-only-testing:CK244UITests/MotionCases/test$case" \
            -resultBundlePath "$out/$name.xcresult" > "$out/$name.log" 2>&1 || status=1
        kill -INT "$rec" 2>/dev/null || true
        wait "$rec" || true
        tail -18 "$out/$name.log"
        test -s "$out/$name.mp4" || status=1
    done
    xcrun simctl spawn "$sim" log show --start "$log_start" --style compact --info \
        --predicate 'subsystem == "com.chenkahana.Jimmy.CK244"' > "$out/$product-trace.log"
    xcrun simctl uninstall "$sim" com.chenkahana.Jimmy || true
    popd
done
python3 "$root/ck244-proof/report.py" "$out" | tee "$out/comparison.txt" || status=1
exit "$status"
