#!/bin/bash
set -Eeuo pipefail
mode=$1
work=$2
out=$3
sim=${4:-}
printf '%s\n' 'PROBE_SCRIPT_START'
mkdir -p "$work/AudioProbe.app" "$out"
probe="$work/AudioProbe.app"
probe_id=org.jimmy.qa.audioprobe
jimmy_id=com.chenkahana.Jimmy
if [[ "$mode" == build ]]; then
python3 - "$probe" "$probe_id" <<'PY'
import math, pathlib, plistlib, struct, sys, wave
p=pathlib.Path(sys.argv[1]); app_id=sys.argv[2]
with (p/'Info.plist').open('wb') as f:
    plistlib.dump({'CFBundleIdentifier':app_id,'CFBundleName':'AudioProbe','CFBundleExecutable':'AudioProbe',
                   'CFBundlePackageType':'APPL','CFBundleShortVersionString':'1.0','CFBundleVersion':'1',
                   'MinimumOSVersion':'27.0','UIDeviceFamily':[1],'UIBackgroundModes':['audio'],
                   'CFBundleSupportedPlatforms':['iPhoneSimulator']},f)
with wave.open(str(p/'tone.wav'),'wb') as w:
    w.setparams((1,2,8000,0,'NONE','not compressed'))
    second=b''.join(struct.pack('<h',round(1300*math.sin(2*math.pi*400*i/8000))) for i in range(8000))
    w.writeframes(second*90)
PY
printf '%s\n' 'PROBE_CLANG_BEGIN'
xcrun --sdk iphonesimulator clang -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target arm64-apple-ios27.0-simulator -fobjc-arc -framework UIKit -framework Foundation -framework AVFoundation \
  "$work/AudioProbe.m" -o "$probe/AudioProbe"
printf '%s\n' 'PROBE_CLANG_DONE'
codesign --force --sign - "$probe"
printf '%s\n' 'PROBE_SIGN_DONE'
exit 0
fi
test "$mode" = measure
test -n "$sim"
xcrun simctl install "$sim" "$probe"
printf '%s\n' 'PROBE_INSTALL_DONE'
probe_data=$(xcrun simctl get_app_container "$sim" "$probe_id" data)/Documents
mkdir -p "$probe_data"
for leg in baseline candidate requested-play; do
    printf '%s\n' "PROBE_LEG_START=$leg"
    mkdir -p "$out/$leg"
    xcrun simctl terminate "$sim" "$jimmy_id" 2>&1 || true
    xcrun simctl terminate "$sim" "$probe_id" 2>&1 || true
    rm -f "$probe_data/sample.json" "$probe_data/interruption.json" "$probe_data/error.json"
    if [[ "$leg" == baseline ]]; then app="$work/baseline.app"; else app="$work/candidate.app"; fi
    xcrun simctl install "$sim" "$app"
    xcrun simctl launch "$sim" "$probe_id" | tee "$out/$leg/probe-launch.txt"
    for j in {1..20}; do
        if [[ -f "$probe_data/error.json" ]]; then cat "$probe_data/error.json"; exit 1; fi
        if [[ -f "$probe_data/sample.json" ]] && jq -e '.playing and .time > 0.75' "$probe_data/sample.json"; then break; fi
        sleep 1
    done
    cp "$probe_data/sample.json" "$out/$leg/before-settings.json"
    jq -e '.playing and .time > 0.75' "$out/$leg/before-settings.json"
    xcrun simctl launch "$sim" com.apple.Preferences
    sleep 4
    cp "$probe_data/sample.json" "$out/$leg/before-jimmy.json"
    test ! -e "$probe_data/interruption.json"
    jq -e --slurpfile before "$out/$leg/before-settings.json" \
      '.playing and .time > ($before[0].time + 2.0)' "$out/$leg/before-jimmy.json"
    if [[ "$leg" == requested-play ]]; then
        SIMCTL_CHILD_JIMMY_DEMO_DB_ID="audio-probe-$(uuidgen)" \
        SIMCTL_CHILD_JIMMY_DEMO_FIXTURE=playback-queue-active \
        SIMCTL_CHILD_JIMMY_DEMO_QUEUE_PLAY_ON_LAUNCH=1 \
          xcrun simctl launch "$sim" "$jimmy_id" -demoLibrary | tee "$out/$leg/jimmy-launch.txt"
    else
        xcrun simctl launch "$sim" "$jimmy_id" | tee "$out/$leg/jimmy-launch.txt"
    fi
    sleep 10
    cp "$probe_data/sample.json" "$out/$leg/after-jimmy.json"
    if [[ -f "$probe_data/interruption.json" ]]; then
        cp "$probe_data/interruption.json" "$out/$leg/interruption.json"
    fi
    xcrun simctl io "$sim" screenshot "$out/$leg/jimmy.png"
done
python3 - "$out" <<'PY'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1]); result={}
for leg in ('baseline','candidate','requested-play'):
    d=p/leg
    before=json.loads((d/'before-jimmy.json').read_text()); after=json.loads((d/'after-jimmy.json').read_text())
    notification=(d/'interruption.json').exists()
    notice=json.loads((d/'interruption.json').read_text()) if notification else {}
    result[leg]={'secondsAdvanced':round(after['time']-before['time'],3),'playing':after['playing'],
                 'noticedInterruption':bool(notice.get('began')),'sampleSpanSeconds':round(after['at']-before['at'],3)}
(p/'prediction.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
assert result['baseline']['noticedInterruption'] and result['baseline']['secondsAdvanced'] < 3, 'baseline did not reproduce the interruption'
assert not result['candidate']['noticedInterruption'] and result['candidate']['playing'] and result['candidate']['secondsAdvanced'] > 7, 'passive candidate launch did not preserve audio'
assert result['requested-play']['noticedInterruption'], 'active candidate playback did not acquire audio focus'
PY
