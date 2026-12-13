#!/usr/bin/env bash
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && $(uname -s) == Darwin ]]
qa=$(git rev-parse HEAD); product=$(git rev-parse HEAD^)
[[ "$qa" == "$GITHUB_SHA" && $(git rev-parse "$product^{tree}") == acfe04e5d0034b20835568eb108ebc2909e65cdf ]]
[[ $(git diff --name-only "$product" "$qa" | grep -vE '^(\.github/workflows/ci\.yml|Tools/(combined-proof|ck248-proof)/)') == '' ]]
old=40ba3dfcf581a8b8528570e692eba8fd967fba8d
w=$(mktemp -d "$RUNNER_TEMP/jimmy-combined.XXXXXXXX"); sim=''
trap 'if [[ -n "$sim" ]]; then xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true; xcrun simctl delete "$sim" >/dev/null 2>&1 || true; fi; rm -rf "$w"' EXIT
harness="$PWD/Tools/combined-proof"; repo=$PWD
export DEVELOPER_DIR="$(find /Applications -maxdepth 1 -name 'Xcode_27*.app' | sort -V | tail -1)/Contents/Developer"
xcodebuild -version | grep -q '^Xcode 27'
command -v xcodegen >/dev/null || brew install xcodegen > "$w/brew.log" 2>&1
printf '%s  %s\n' '737bd53db36f2a09183f9493902b6197e7c9ef2d255c4d11d780b7a21c1da7ac' "$harness/hpr-original.patch" | shasum -a 256 -c - >/dev/null
for pair in "old:$old" "new:$product" "off:$product"; do
  kind=${pair%%:*}; src="$w/$kind"; mkdir "$src"
  git archive "${pair#*:}" | tar -xf - -C "$src"
  (cd "$src"; git apply --check "$harness/hpr-original.patch"; git apply "$harness/hpr-original.patch")
  cp "$harness/PrivateHPRNativeProof.swift" "$src/JimmyUITests/PrivateHPRNativeProof.swift"
  cp "$harness/DiscoverProductionProof.yml" "$src/DiscoverProductionProof.yml"
  (cd "$src"; xcodegen generate --spec DiscoverProductionProof.yml > "$w/$kind-gen.log" 2>&1)
done
template=$(xcrun simctl list devices available -j | jq -r '[.devices|to_entries[]|select(.key|contains("SimRuntime.iOS-27-"))|.value[]|select(.isAvailable and (.name|startswith("iPhone")))][0].udid // empty')
[[ -n "$template" ]]; sim=$(xcrun simctl clone "$template" 'Jimmy combined isolated upgrade')
xcrun simctl boot "$sim"; xcrun simctl bootstatus "$sim" -b > "$w/boot.log" 2>&1
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool NO
build_and_test() {
  local kind=$1 build=$2 test=$3 app clone_result
  local -a args=( -project Jimmy.xcodeproj -scheme JimmyDiscoverProductionProof -configuration Debug -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$w/dd-$kind" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO "CURRENT_PROJECT_VERSION=$build" )
  if [[ "$kind" != off ]]; then args+=( 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG JIMMY_PRIVATE_HPR_PREVIEW' ); fi
  cd "$w/$kind"
  xcodebuild "${args[@]}" build-for-testing > "$w/$kind-build.log" 2>&1 || { echo "$kind BUILD_FAILED"; return 1; }
  app="$w/dd-$kind/Build/Products/Debug-iphonesimulator/Jimmy.app"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" == com.chenkahana.Jimmy ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")" == "$build" ]]
  xcrun simctl install "$sim" "$app"
  clone_result=$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy app)
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$clone_result/Info.plist")" == "$build" ]]
  xcodebuild "${args[@]}" test-without-building "-only-testing:JimmyDiscoverProductionUITests/PrivateHPRNativeProof/$test" -resultBundlePath "$w/$kind.xcresult" > "$w/$kind-test.log" 2>&1 || { echo "$kind TEST_FAILED"; return 1; }
  echo "$kind NAMED_TEST_PASS"
}
build_and_test old 202612131200 testSeedInstalledPilotForUpgrade
container=$(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data)
build_and_test new 202612131201 testInPlaceUpgradePreservesPilotAndStore
[[ $(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data) == "$container" ]]
build_and_test off 202612131202 testOrdinaryBuildDoesNotExposePreviewWithPriorOptIn
[[ $(xcrun simctl get_app_container "$sim" com.chenkahana.Jimmy data) == "$container" ]]
python3 - "$w" <<'PY'
import pathlib, re, sys
w=pathlib.Path(sys.argv[1]); pattern=r'queue=[0-9A-Fa-f,-]+;follow=[0-9A-Fa-f,-]+;storedPreview=false'
a=[]
for leg, marker in [('old','BEFORE'),('new','AFTER'),('off','OFF')]:
    lines=(w/f'{leg}-test.log').read_text(errors='replace')
    hits=set(re.findall(r'JIMMY_COMBINED '+marker+r' ('+pattern+r')',lines)); assert len(hits)==1, marker
    a.append(hits.pop())
assert a[0]==a[1]==a[2]
PY
echo SAME_CONTAINER_QUEUE_FOLLOW_PASS
cd "$repo"
CK248_APPROVED_HOSTED_SLOT=1 bash Tools/ck248-proof/run.sh "$product" "$w/queue-evidence" > "$w/queue.log" 2>&1 || { echo CK248_NATIVE_FAILED; exit 1; }
echo CK248_NATIVE_PASS
mkdir "$w/package"; git archive "$product" | tar -xf - -C "$w/package"
(cd "$w/package"; swift test --package-path Packages/JimmyKit > "$w/package.log" 2>&1) || { echo PACKAGE_SUITE_FAILED; exit 1; }
echo EXACT_PRODUCT_PACKAGE_SUITE_PASS
