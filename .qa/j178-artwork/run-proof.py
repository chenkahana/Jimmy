#!/usr/bin/env python3
"""Unsigned simulator only. The reviewed checkout supplies fixtures; never use the user's library."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import struct
import tempfile
import time
import urllib.request
import uuid
import zipfile

BASE = 'b957036b01f8e0ee24560afdf1f62d4ba0e55644'
TREE = 'd7f7854fa921f8c93272b76d753dd8c925814750'
PATCH = 'da7048f118eb42fab82323b4299c5e9f1f5e2bb56cb484279057c564db1f40b4'
XCODEGEN = '85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b'
FIX = Path(__file__).resolve().parent
SRC = Path(os.environ['GITHUB_WORKSPACE'])
OUT = Path(os.environ['RUNNER_TEMP']) / 'j178-artwork-proof'
MODE = 'baseline-and-reviewed-mini-v2'
CHECKED = {'QueueArtworkNativeProofTests.swift','fixture-origin.py','mini-v2.patch','run-proof.py'}


def run(args, *, cwd=None, capture=False, timeout=240):
    result = subprocess.run(args, cwd=cwd, check=True, text=True, capture_output=True, timeout=timeout)
    return result.stdout if capture else None


def cmd(*args, cwd=None, timeout=240):
    return run(args, cwd=cwd, capture=True, timeout=timeout).strip()


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def simjson(kind):
    return json.loads(cmd('xcrun','simctl','list',kind,'--json'))


def install_tool(root):
    zip_path = root / 'xcodegen.zip'
    run(['curl','-q','-fsSL','--proto','=https','--proto-redir','=https','--max-time','60','-o',zip_path,
         'https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip'])
    assert sha(zip_path) == XCODEGEN
    seen = set()
    with zipfile.ZipFile(zip_path) as z:
        for entry in z.infolist():
            p = Path(entry.filename)
            if p.is_absolute() or '..' in p.parts or p.parts[0] != 'xcodegen' or entry.filename in seen:
                raise RuntimeError('Unexpected XcodeGen path')
            seen.add(entry.filename)
            if entry.is_dir() or entry.filename in {'xcodegen/LICENSE','xcodegen/install.sh'}:
                continue
            executable = entry.filename == 'xcodegen/bin/xcodegen'
            assert executable or (entry.filename.startswith('xcodegen/share/xcodegen/SettingPresets/') and entry.filename.endswith('.yml'))
            assert (entry.external_attr >> 16) & 0o170000 == 0o100000
            dst = root / p
            dst.parent.mkdir(parents=True, exist_ok=True)
            with dst.open('xb') as out:
                out.write(z.read(entry))
            dst.chmod(0o700 if executable else 0o600)
    tool = root / 'xcodegen/bin/xcodegen'
    assert cmd(tool, '--version') == 'Version: 2.49.1'
    return tool


def named_devices(name):
    return [d for devices in simjson('devices')['devices'].values() for d in devices if d['name'] == name]


def checked_source(expected_paths):
    assert cmd('git','rev-parse','HEAD^',cwd=SRC) == BASE
    assert cmd('git','rev-parse',f'{BASE}^{{tree}}',cwd=SRC) == TREE
    assert set(cmd('git','diff','--name-only',BASE,'HEAD',cwd=SRC).splitlines()) == expected_paths
    assert sha(FIX/'mini-v2.patch') == PATCH


def stop_group(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    deadline = time.monotonic()+4
    while time.monotonic() < deadline:
        proc.poll()
        try: os.killpg(proc.pid, 0)
        except ProcessLookupError: break
        time.sleep(0.05)
    else:
        try: os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError: pass
    proc.wait(timeout=5)
    try: os.killpg(proc.pid, 0)
    except ProcessLookupError: return
    raise RuntimeError('Owned process group still exists after bounded cleanup')


def add_geometry_probe(p):
    comp = p/'Jimmy/Views/Components/EpisodeArtwork.swift'
    text = comp.read_text(); anchor = '        .accessibilityHidden(true)\n\n        if let episodeID = queueEpisodeID'
    assert text.count(anchor)==1
    text = text.replace(anchor, '        .accessibilityHidden(true)\n        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measured in\n            if let episodeID = queueEpisodeID { J178ProofGeometry.rows[episodeID] = measured }\n        }\n\n        if let episodeID = queueEpisodeID')
    comp.write_text(text + '\n// Measure the mounted artwork frames only; this file is temporary in the QA worktree.\n@MainActor enum J178ProofGeometry {\n    static var rows: [UUID: CGRect] = [:]\n    static var mini: CGRect?\n}\n')
    comp = p/'Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift'
    text=comp.read_text(); anchor='                        artworkSlot(presentation, side: isExpanded ? 36 : 28)\n'
    assert text.count(anchor)==1
    comp.write_text(text.replace(anchor,anchor+'                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measured in\n                                J178ProofGeometry.mini = measured\n                            }\n'))


def verify_cases(data, sim, use_patch):
    expected = {'QueueArtworkNativeProofTests': {'testScreenshotArtworkMatrix','testRetainedCurrentOwnerWithAndWithoutHandoffEnvironment'}}
    if use_patch: expected['QueueArtworkRegressionTests']={'testMiniOwnerArtworkRejectsABAAndClearsOnError'}
    def children(n,names):
        x=n.get('children'); assert isinstance(x,list) and len(x)==len(names)
        assert {a['name'] for a in x}==set(names)
        return x
    def kind(n,t): assert n['nodeType']==t and n['result']=='Passed'
    devices=data['devices']; assert len(devices)==1 and devices[0]['deviceId'].lower()==sim.lower() and devices[0]['platform']=='iOS Simulator'
    configs=data['testPlanConfigurations']; assert len(configs)==1 and configs[0]['configurationName']=='Test Scheme Action' and configs[0]['configurationId']=='1'
    plan,=data['testNodes']; kind(plan,'Test Plan'); assert plan['name']=='Jimmy'
    bundle,=children(plan,['JimmyTests']); kind(bundle,'Unit test bundle'); found=set()
    for suite in children(bundle,expected):
        kind(suite,'Test Suite'); name=suite['name']; cases=suite['children']; assert len(cases)==len(expected[name]); names=set()
        for case in cases:
            kind(case,'Test Case')
            label=case['nodeIdentifier'].removesuffix('()'); assert label.startswith(name+'/'); assert label not in found
            names.add(label.split('/',1)[1]); found.add(label)
            execution=case.get('children',[])
            if execution:
                node,=execution; kind(node,'Test Case Run'); assert node.get('children',[])==[]
        assert names==expected[name]
    return sorted(found)


def verify_png_names(attachment_dir, remount):
    wanted={'01-owner-fallback-and-both-origins-failed','02-same-visible-row-after-both-origins-recover',
            '04-retained-owner-no-handoff','05-retained-owner-handoff-environment','06-retained-owner-after-mounted-queue-handoff'}
    if remount: wanted.add('03-positive-control-same-row-after-remount')
    manifest=json.loads((attachment_dir/'manifest.json').read_bytes()); found=set()
    assert isinstance(manifest,list)
    for case in manifest:
        for a in case['attachments']:
            name=a['suggestedHumanReadableName']; name=re.sub(r'(?:_[0-9]+(?:_[0-9a-fA-F-]{36})?)?\.png$','',name)
            if not name.startswith('j178-artwork-'): continue
            key=name.removeprefix('j178-artwork-'); assert key in wanted and key not in found
            file=attachment_dir/a['exportedFileName']; assert file.parent==attachment_dir and file.is_file() and not file.is_symlink()
            with file.open('rb') as fin: png=fin.read(24)
            assert png[:8]==b'\x89PNG\r\n\x1a\n' and png[12:16]==b'IHDR'
            assert min(struct.unpack('>II',png[16:24])) >= 150
            found.add(key)
    assert found == wanted, 'Required named synthetic screenshots incomplete'
    return len(found)


def phase(name, tool, root, sim, use_patch):
    p = root / name
    run(['git','worktree','add','-q','--detach',p,BASE],cwd=SRC)
    try:
        assert cmd('git','rev-parse','HEAD^{tree}',cwd=p) == TREE
        if use_patch:
            run(['git','apply','--check',FIX/'mini-v2.patch'],cwd=p)
            run(['git','apply',FIX/'mini-v2.patch'],cwd=p)
        nonce = uuid.uuid4().hex
        test = (FIX/'QueueArtworkNativeProofTests.swift').read_text()
        assert test.count('__J178_NONCE__')==test.count('__J178_EXPECTS_MINI_FIX__')==1
        (p/'Tests/JimmyTests/QueueArtworkNativeProofTests.swift').write_text(test.replace('__J178_NONCE__',nonce).replace('__J178_EXPECTS_MINI_FIX__',str(use_patch).lower()))
        add_geometry_probe(p)
        # Keep generated app inputs tied to exact source + reviewed patch + test only instrumentation.
        changes = cmd('git','status','--porcelain',cwd=p)
        expected = {'?? Tests/JimmyTests/QueueArtworkNativeProofTests.swift',
                    'M Jimmy/Views/Components/EpisodeArtwork.swift',
                    'M Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift'}
        if use_patch:
            expected |= {'M '+path for path in ('Jimmy/Views/Components/NowPlaying/NativeMiniPlayerView.swift',
                'Packages/JimmyKit/Sources/JimmyKit/Playback/Playback.swift','Packages/JimmyKit/Sources/JimmyKit/Store/Store+Episodes.swift',
                'Packages/JimmyKit/Tests/JimmyKitTests/Store/StoreEpisodesTests.swift','Tests/JimmyTests/QueueArtworkRegressionTests.swift')}
        assert {l.strip() for l in changes.splitlines()} == expected
        run([tool,'generate','--quiet'], cwd=p)
        lock = p/'Jimmy.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
        lock.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(p/'Packages/JimmyKit/Package.resolved', lock)
        server = subprocess.Popen([sys.executable,str(FIX/'fixture-origin.py'),nonce],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
        try:
            status = None
            direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            for _ in range(20):
                if server.poll() is not None: raise RuntimeError('Fixture port was not owned')
                try:
                    with direct.open(f'http://127.0.0.1:17328/{nonce}/stats',timeout=1) as r:
                        status = json.load(r)
                    break
                except OSError:
                    time.sleep(0.1)
            assert status == {'episodeAttempts':0,'ownerAttempts':0,'recovered':False}
            result = root/f'{name}.xcresult'
            tests = ['-only-testing:JimmyTests/QueueArtworkNativeProofTests']
            if use_patch: tests += ['-only-testing:JimmyTests/QueueArtworkRegressionTests/testMiniOwnerArtworkRejectsABAAndClearsOnError']
            result_code = None
            with (root/f'{name}.test.log').open('w') as log:
                process = subprocess.Popen(['xcodebuild','-project','Jimmy.xcodeproj','-scheme','Jimmy','-configuration','Release',
                    '-destination',f'platform=iOS Simulator,id={sim}','-parallel-testing-enabled','NO',
                    '-derivedDataPath',str(root/'derived'),'-resultBundlePath',str(result),'-test-iterations','1',
                    'CODE_SIGNING_ALLOWED=NO','CODE_SIGNING_REQUIRED=NO','ENABLE_TESTABILITY=YES','-disableAutomaticPackageResolution',
                    '-onlyUsePackageVersionsFromResolvedFile',*tests,'test'],cwd=p,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
                try: result_code = process.wait(timeout=1050)
                finally: stop_group(process)
            output = (root/f'{name}.test.log').read_text(errors='replace')
            markers = re.findall(r'J178_ART_(?:ROWS equalOwner=true distinctOwner=true unchangedEpisode=(?:true|false) unchangedOwner=(?:true|false) episodeBefore=\d+ ownerBefore=\d+ episodeAfter=\d+ ownerAfter=\d+|MINI handoffEnvironment=(?:true|false) matched=(?:true|false) anchored=true)',output)
            assert lock.read_bytes() == (p/'Packages/JimmyKit/Package.resolved').read_bytes()
            if result_code != 0 or len(markers) != 3: raise RuntimeError('Native test matrix failed or incomplete')
            exact_cases=verify_cases(json.loads(cmd('xcrun','xcresulttool','get','test-results','tests','--path',result,timeout=45)),sim,use_patch)
            row,= [x for x in markers if x.startswith('J178_ART_ROWS ')]
            expected_pink = str(use_patch).lower()
            for val in ('true','false'):
                assert markers.count(f'J178_ART_MINI handoffEnvironment={val} matched={expected_pink} anchored=true')==1
            attach = root / f'{name}-screens'
            run(['xcrun','xcresulttool','export','attachments','--path',result,'--output-path',attach],timeout=90)
            count=verify_png_names(attach,'unchangedEpisode=false' in row)
            receipt = {'phase':name,'base':BASE,'tree':TREE,'patch_sha256':PATCH if use_patch else None,
                       'fixture_sha256':{f:sha(FIX/f) for f in CHECKED},'passed_cases':exact_cases,
                       'owned_simulator_match':True,'host_loopback_proxy_bypassed':True,
                       'sim_cfnetwork_direct':True,'named_png_count':count,'metrics':markers}
            print('J178_SANITIZED_PROOF '+json.dumps(receipt,sort_keys=True),flush=True)
        finally:
            stop_group(server)
    finally:
        run(['git','worktree','remove','--force',p],cwd=SRC)


def main():
    assert os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
    assert os.environ.get('GITHUB_REPOSITORY') == 'chenkahana/Jimmy'
    assert os.environ.get('GITHUB_REF') == 'refs/heads/qa/jimmy-178-artwork-native-proof'
    assert os.environ.get('GITHUB_EVENT_NAME') == 'push' and os.environ.get('GITHUB_RUN_ATTEMPT') == '1'
    checked_source({'.github/workflows/j178-artwork-fixture-proof.yml'}|{f'.qa/j178-artwork/{f}' for f in CHECKED})
    OUT.mkdir(mode=0o700)
    version = cmd('xcodebuild','-version')
    assert version == 'Xcode 27.3\nBuild version 27C47', version
    runtimes=[r['identifier'] for r in simjson('runtimes')['runtimes'] if r['version']=='27.2' and r['isAvailable'] and r['buildversion']=='24B8117' and 'iOS' in r['name']]
    types=[d['identifier'] for d in simjson('devicetypes')['devicetypes'] if d['name']=='iPhone 18 Pro']
    assert len(runtimes) == len(types) == 1, 'Exact admitted iOS fixture device unavailable'
    name=f'J178-artwork-{os.environ["GITHUB_RUN_ID"]}-{uuid.uuid4().hex}'
    (OUT/'simulator.json').write_text(json.dumps({'name':name,'target':types[0],'runtime':runtimes[0],'mode':MODE,'xcode':version})+'\n')
    assert not named_devices(name)
    with tempfile.TemporaryDirectory(prefix='j178-artwork-',dir=os.environ['RUNNER_TEMP']) as temp:
        root=Path(temp)
        tool=install_tool(root)
        try:
            sim=cmd('xcrun','simctl','create',name,types[0],runtimes[0],timeout=45)
            assert re.fullmatch(r'[0-9A-Fa-f-]{36}',sim)
            assert [d['udid'] for d in named_devices(name)] == [sim]
            run(['xcrun','simctl','boot',sim]); run(['xcrun','simctl','bootstatus',sim,'-b'])
            run(['xcrun','simctl','ui',sim,'appearance','dark'])
            phase('baseline',tool,root,sim,False)
            run(['xcrun','simctl','shutdown',sim]); run(['xcrun','simctl','erase',sim]); run(['xcrun','simctl','boot',sim]); run(['xcrun','simctl','bootstatus',sim,'-b'])
            run(['xcrun','simctl','ui',sim,'appearance','dark'])
            phase('reviewed-mini-v2',tool,root,sim,True)
        finally:
            found=named_devices(name)
            if len(found)>1: raise RuntimeError('Ambiguous simulator cleanup')
            if found:
                sim=found[0]['udid']
                subprocess.run(['xcrun','simctl','shutdown',sim],timeout=45,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                run(['xcrun','simctl','delete',sim],timeout=45)
            assert not named_devices(name), 'Owned simulator was not deleted'
            print('J178_ART_SIM_CLEANUP_PASS',flush=True)

if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        main()
    except Exception as error:
        print('J178_ART_PROOF_FAIL '+type(error).__name__,file=sys.stderr,flush=True)
        raise SystemExit(1) from None
