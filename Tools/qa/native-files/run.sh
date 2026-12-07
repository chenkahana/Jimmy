#!/usr/bin/env bash
set -euo pipefail
kind="$1"
suite="$GITHUB_WORKSPACE/harness/Tools/qa/native-files"
out="$RUNNER_TEMP/native-files"
mkdir -p "$out" QANativeFiles
exec > >(tee "$out/driver.log") 2>&1
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(git rev-parse HEAD)" = 1cbf94bfb4735ddd77b532d940926986de1c94e3
git rev-parse HEAD > "$out/source.txt"
xcode=$(ls -d /Applications/Xcode_27*.app | sort -V | tail -1)
sudo xcode-select -s "$xcode"
xcodebuild -version
template="$(xcrun simctl list devices available -j | jq -er '[.devices|to_entries[]|select(.key|contains("SimRuntime.iOS-27-"))|.value[]|select(.isAvailable and (.name|startswith("iPhone")))] | (map(select(.name=="iPhone 17 Pro")) + .) | first | .udid')"
sim="$(xcrun simctl clone "$template" "Jimmy native files $GITHUB_RUN_ID $kind")"
server=
recorder=
cleanup() {
  if [ -n "$recorder" ]; then kill -INT "$recorder" 2>/dev/null || true; wait "$recorder" 2>/dev/null || true; fi
  xcrun simctl io "$sim" screenshot "$out/end.png" || true
  xcrun simctl shutdown "$sim" || true
  xcrun simctl delete "$sim" || true
  if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; fi
}
trap cleanup EXIT
xcrun simctl erase "$sim"
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
mkdir -p "$RUNNER_TEMP/xcodegen-qa"
curl -fsSL --max-time 90 -o "$RUNNER_TEMP/xcodegen-qa/xcodegen.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.46.0/xcodegen.zip
(cd "$RUNNER_TEMP/xcodegen-qa"; echo '4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806  xcodegen.zip' | shasum -a 256 -c; unzip -q xcodegen.zip)
cp "$suite/NativeFiles.swift" QANativeFiles/
python3 - <<'PY'
from pathlib import Path
p = Path("project.yml")
s = p.read_text()
target = """  NativeFileUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [QANativeFiles]
    dependencies:
      - target: Jimmy
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.chenkahana.Jimmy.NativeFileUITests
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: Jimmy
        SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated
"""
scheme = """schemes:
  NativeFileQA:
    build:
      targets:
        Jimmy: all
        NativeFileUITests: [test]
    test:
      config: Release
      targets: [NativeFileUITests]
"""
assert s.count("\nschemes:\n") == 1
p.write_text(s.replace("\nschemes:\n", "\n" + target + scheme))
PY
helper="$RUNNER_TEMP/FixtureShelf.app"
mkdir -p "$helper"
cp "$suite/FixtureShelf.plist" "$helper/Info.plist"
xcrun --sdk iphonesimulator swiftc -parse-as-library -target "$(uname -m)-apple-ios27.0-simulator" \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" "$suite/FixtureShelf.swift" -o "$helper/FixtureShelf"
codesign --force --sign - "$helper"
xcrun simctl install "$sim" "$helper"
xcrun simctl launch "$sim" com.chenkahana.JimmyQA.FixtureShelf
c="$(xcrun simctl get_app_container "$sim" com.chenkahana.JimmyQA.FixtureShelf data)"
mkdir -p "$c/Documents"
case "$kind" in
  OPML) fixture="qa-opml-47.opml" ;;
  Spotify) fixture="YourLibrary.json" ;;
  Google) fixture="qa-takeout-50.json" ;;
  PodcastHistory) fixture="qa-podcast-history.json" ;;
  AppleStyleOPML|AppleStyleOPMLExport) fixture="qa-apple-style-48.opml" ;;
  *) exit 2 ;;
esac
cp "$suite/$fixture" "$c/Documents/$fixture"
shasum -a 256 "$c/Documents/$fixture" | tee "$out/fixture.sha256"
xcrun simctl terminate "$sim" com.chenkahana.JimmyQA.FixtureShelf
cd "$GITHUB_WORKSPACE/product"
python3 "$suite/feed.py" > "$out/feed.log" 2>&1 &
server=$!
for i in {1..20}; do curl --noproxy '*' --max-time 2 -fsS http://127.0.0.1:18761/health >/dev/null && break; sleep .5; done
curl --noproxy '*' --max-time 2 -fsS http://127.0.0.1:18761/health >/dev/null
"$RUNNER_TEMP/xcodegen-qa/xcodegen/bin/xcodegen" generate --quiet
opts=(-project Jimmy.xcodeproj -scheme NativeFileQA -configuration Release -destination "id=$sim" -parallel-testing-enabled NO -derivedDataPath "$RUNNER_TEMP/NativeFileBuild" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
xcodebuild "${opts[@]}" build-for-testing > "$out/build.log" 2>&1 || { tail -100 "$out/build.log"; exit 1; }
app="$RUNNER_TEMP/NativeFileBuild/Build/Products/Release-iphonesimulator/Jimmy.app"
shasum -a 256 "$app/Jimmy" | tee "$out/executable.sha256"
git diff --exit-code -- Jimmy Packages/JimmyKit
rc=0
xcrun simctl io "$sim" recordVideo "$out/ui.mp4" > "$out/recording.log" 2>&1 &
recorder=$!
xcodebuild "${opts[@]}" -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -maximum-test-execution-time-allowance 330 -only-testing:"NativeFileUITests/NativeFiles/test$kind" -resultBundlePath "$out/result.xcresult" test-without-building > "$out/xctest.log" 2>&1 || rc=$?
tail -120 "$out/xctest.log"
if [ -d "$out/result.xcresult" ]; then
  xcrun xcresulttool export attachments --path "$out/result.xcresult" --output-path "$out/attachments" || true
  xcrun xcresulttool get test-results summary --path "$out/result.xcresult" --compact > "$out/summary.json" || true
fi
if [ "$kind" = PodcastHistory ] && [ "$rc" -eq 0 ]; then
  xcrun simctl terminate "$sim" com.chenkahana.Jimmy || true
  jc="$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data)"
  python3 "$suite/check-history.py" "$jc" 2>&1 | tee "$out/history-on-disk.txt"
fi
if [ "$kind" = AppleStyleOPML ] && [ "$rc" -eq 0 ]; then
  xcrun simctl terminate "$sim" com.chenkahana.Jimmy || true
  jc="$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data)"
  python3 "$suite/check-apple-style.py" "$jc" 2>&1 | tee "$out/apple-style-on-disk.txt"
  grep -q '/apple-style-orchard.xml ' "$out/feed.log"
  grep -q '/apple-style-cedar.xml ' "$out/feed.log"
fi
if [ "$kind" = AppleStyleOPMLExport ] && [ "$rc" -eq 0 ]; then
  jc="$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data)"
  python3 "$suite/check-export-bytes.py" "$jc" "$out" 2>&1 | tee "$out/native-export-bytes.txt"
fi
exit "$rc"
