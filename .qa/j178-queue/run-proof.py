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
XCODEGEN = '85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b'
FIX = Path(__file__).resolve().parent
SRC = Path(os.environ['GITHUB_WORKSPACE'])
CHECKED = {'QueueArtworkNativeProofTests.swift','fixture-origin.py','run-proof.py'}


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
    comp.write_text(text + '\n// Measure the mounted artwork frames only; this file is temporary in the QA worktree.\n@MainActor enum J178ProofGeometry {\n    static var rows: [UUID: CGRect] = [:]\n}\n')
def verify_cases(data, sim):
    expected = {'QueueArtworkNativeProofTests': {'testScreenshotArtworkMatrix'}}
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
    wanted={'01-owner-fallback-and-both-origins-failed','02-same-visible-row-after-both-origins-recover'}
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



from contextlib import contextmanager


@contextmanager
def stage(label):
    try:
        yield
    except Exception as exc:
        print(f'J178_QUEUE_STAGE {label} failed {type(exc).__name__}',flush=True)
        raise
    print(f'J178_QUEUE_STAGE {label} passed',flush=True)


def private_run(args, cwd, log_path, timeout):
    with log_path.open('w') as log:
        proc = subprocess.Popen(args,cwd=cwd,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
        try: return proc.wait(timeout=timeout)
        finally: stop_group(proc)


def verify_dependencies(p, packages):
    pin = json.loads((p/'Packages/JimmyKit/Package.resolved').read_bytes())['pins']
    assert len(pin)==1 and pin[0]['identity']=='grdb.swift'
    assert pin[0]['state']=={'revision':'92a554cd0d5e8d67cb18993c6054e73fe42c066c','version':'7.12.0'}
    lock=p/'Jimmy.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
    got=json.loads(lock.read_bytes())['pins']
    assert len(got)==1 and got[0]['identity']==pin[0]['identity'] and got[0]['state']==pin[0]['state']
    assert got[0]['location'].removesuffix('.git')==pin[0]['location'].removesuffix('.git')
    checkouts=[c for c in (packages/'checkouts').iterdir() if c.name.lower()=='grdb.swift']
    assert len(checkouts)==1 and cmd('git','rev-parse','HEAD',cwd=checkouts[0])==pin[0]['state']['revision']


def emit_native_progress(output):
    allowed={'direct_proxy_pass','nonce_origin_pass','queue_mounted','owners_and_failures_pass',
             'unchanged_row_measured','remount_positive_control_pass'}
    progress=re.findall(r'J178_QUEUE_NATIVE_STAGE ([a-z_]+)',output)
    assert len(progress)==len(set(progress)) and set(progress)<=allowed
    for item in progress: print('J178_QUEUE_NATIVE_STAGE '+item,flush=True)
    return progress


def diagnose_xcode(output, progress):
    if re.search(r'QueueArtworkNativeProofTests\.swift:\d+:\d+: error:',output): return 'fixture_compile'
    if re.search(r'EpisodeArtwork\.swift:\d+:\d+: error:',output): return 'mounted_probe_compile'
    if re.search(r'error:.*(?:resolve|package|dependency)',output,re.I): return 'dependency_resolution'
    if progress: return 'after_'+progress[-1]
    if 'Cannot verify simulator proxy settings' in output or 'Simulator fixture route was not proven direct' in output:
        return 'simulator_proxy_unverified'
    if 'could not launch' in output.lower() or 'failed to launch' in output.lower(): return 'simulator_test_host_launch'
    if re.search(r'\berror:',output): return 'unclassified_xcode_error'
    return 'test_not_proven'


def proof(root, tool, sim):
    p=root/'source'
    created=False
    try:
        with stage('exact_source_and_geometry_probe'):
            run(['git','worktree','add','-q','--detach',p,BASE],cwd=SRC)
            created=True
            assert cmd('git','rev-parse','HEAD^{tree}',cwd=p)==TREE
            nonce=uuid.uuid4().hex
            test=(FIX/'QueueArtworkNativeProofTests.swift').read_text()
            assert test.count('__J178_NONCE__')==1
            (p/'Tests/JimmyTests/QueueArtworkNativeProofTests.swift').write_text(test.replace('__J178_NONCE__',nonce))
            add_geometry_probe(p)
            assert {l.strip() for l in cmd('git','status','--porcelain',cwd=p).splitlines()} == {
                'M Jimmy/Views/Components/EpisodeArtwork.swift','?? Tests/JimmyTests/QueueArtworkNativeProofTests.swift'}
        with stage('xcodegen'):
            run([tool,'generate','--quiet'],cwd=p,timeout=60)
        with stage('resolve_and_pin_exact_GRDB'):
            packages=root/'packages'
            xcode=['xcodebuild','-project','Jimmy.xcodeproj','-scheme','Jimmy','-clonedSourcePackagesDirPath',str(packages)]
            rc=private_run(xcode+['-resolvePackageDependencies'],p,root/'resolve.log',180)
            if rc: raise RuntimeError('Xcode package resolution failed')
            verify_dependencies(p,packages)
        server=subprocess.Popen([sys.executable,str(FIX/'fixture-origin.py'),nonce],stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL,start_new_session=True)
        try:
            with stage('nonce_bound_nonproxy_host_listener'):
                direct=urllib.request.build_opener(urllib.request.ProxyHandler({}))
                status=None
                for _ in range(25):
                    if server.poll() is not None: raise RuntimeError('Fixture port not owned')
                    try:
                        with direct.open(f'http://127.0.0.1:17328/{nonce}/stats',timeout=1) as r: status=json.load(r)
                        break
                    except OSError: time.sleep(.1)
                assert server.poll() is None and status=={'episodeAttempts':0,'ownerAttempts':0,'recovered':False}
            with stage('unsigned_single_queue_test'):
                result=root/'queue.xcresult'; log=root/'test.log'
                rc=private_run(xcode+['-configuration','Release','-destination',f'platform=iOS Simulator,id={sim}',
                    '-parallel-testing-enabled','NO','-derivedDataPath',str(root/'derived'),'-resultBundlePath',str(result),
                    '-test-iterations','1','CODE_SIGNING_ALLOWED=NO','CODE_SIGNING_REQUIRED=NO','ENABLE_TESTABILITY=YES',
                    '-disableAutomaticPackageResolution','-onlyUsePackageVersionsFromResolvedFile',
                    '-only-testing:JimmyTests/QueueArtworkNativeProofTests/testScreenshotArtworkMatrix','test'],p,log,960)
                output=log.read_text(errors='replace'); progress=emit_native_progress(output)
                if rc:
                    print('J178_QUEUE_XCODE_FAILURE '+diagnose_xcode(output,progress),flush=True)
                    raise RuntimeError('Xcode test did not pass')
            with stage('verify_dependency_pins_after_test'):
                verify_dependencies(p,packages)
            with stage('verify_exact_executed_case_and_owned_simulator'):
                cases=verify_cases(json.loads(cmd('xcrun','xcresulttool','get','test-results','tests','--path',result,timeout=45)),sim)
                markers=re.findall(r'J178_ART_ROWS equalOwner=true distinctOwner=true unchangedEpisode=(?:true|false) unchangedOwner=(?:true|false) episodeBefore=\d+ ownerBefore=\d+ episodeAfter=\d+ ownerAfter=\d+',output)
                row,=markers
                assert {'direct_proxy_pass','nonce_origin_pass','queue_mounted','owners_and_failures_pass','unchanged_row_measured'} <= set(progress)
            with stage('verify_private_named_pngs'):
                attach=root/'screens'
                run(['xcrun','xcresulttool','export','attachments','--path',result,'--output-path',attach],timeout=75)
                count=verify_png_names(attach,'unchangedEpisode=false' in row)
            print('J178_QUEUE_SANITIZED_PROOF '+json.dumps(dict(base=BASE,tree=TREE,fixture_sha256={f:sha(FIX/f) for f in CHECKED},
                  cases=cases,owned_simulator=True,local_named_png_count=count,metrics=row),sort_keys=True),flush=True)
        finally:
            with stage('nonce_listener_process_group_cleanup'):
                stop_group(server)
    finally:
        if created:
            with stage('exact_disposable_worktree_cleanup'):
                run(['git','worktree','remove','--force',p],cwd=SRC)


def main():
    with stage('host_and_source_admission'):
        assert os.environ.get('RUNNER_ENVIRONMENT')=='github-hosted' and os.environ.get('RUNNER_ARCH')=='ARM64'
        assert os.environ.get('GITHUB_REPOSITORY')=='chenkahana/Jimmy'
        assert os.environ.get('GITHUB_REF')=='refs/heads/qa/jimmy-178-queue-artwork-proof'
        assert os.environ.get('GITHUB_EVENT_NAME')=='push' and os.environ.get('GITHUB_RUN_ATTEMPT')=='1'
        checked_source({'.github/workflows/j178-queue-artwork-proof.yml'}|{f'.qa/j178-queue/{f}' for f in CHECKED})
    with stage('exact_Xcode_and_iOS_admission'):
        assert cmd('xcodebuild','-version')=='Xcode 27.3\nBuild version 27C47'
        runtimes=[r['identifier'] for r in simjson('runtimes')['runtimes'] if r['version']=='27.2' and r['isAvailable'] and r['buildversion']=='24B8117' and 'iOS' in r['name']]
        types=[d['identifier'] for d in simjson('devicetypes')['devicetypes'] if d['name']=='iPhone 18 Pro']
        assert len(runtimes)==len(types)==1
    name=f'J178-queue-{os.environ["GITHUB_RUN_ID"]}-{uuid.uuid4().hex}'
    assert not named_devices(name)
    with tempfile.TemporaryDirectory(prefix='j178-queue-',dir=os.environ['RUNNER_TEMP']) as temp:
        root=Path(temp)
        with stage('pinned_XcodeGen'):
            tool=install_tool(root)
        try:
            with stage('allocate_exact_owned_simulator'):
                sim=cmd('xcrun','simctl','create',name,types[0],runtimes[0],timeout=45)
                assert re.fullmatch(r'[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}',sim)
                assert [d['udid'] for d in named_devices(name)]==[sim]
            with stage('owned_simulator_boot'):
                run(['xcrun','simctl','boot',sim],timeout=60)
                run(['xcrun','simctl','bootstatus',sim,'-b'],timeout=330)
                run(['xcrun','simctl','ui',sim,'appearance','dark'],timeout=30)
            proof(root,tool,sim)
        finally:
            with stage('owned_simulator_cleanup'):
                found=named_devices(name)
                if len(found)>1: raise RuntimeError('Ambiguous owned simulator')
                if found:
                    target=found[0]['udid']
                    if found[0]['state']!='Shutdown': run(['xcrun','simctl','shutdown',target],timeout=45)
                    run(['xcrun','simctl','delete',target],timeout=45)
                assert not named_devices(name)
    print('J178_QUEUE_PRIVATE_SCRATCH_REMOVED',flush=True)

if __name__=='__main__':
    signal.signal(signal.SIGTERM,lambda *_: sys.exit(143))
    try: main()
    except Exception: raise SystemExit(1) from None
