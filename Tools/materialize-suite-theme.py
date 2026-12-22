#!/usr/bin/env python3
"""Build-time prototype: resolve the public theme data at a reviewed Git package lock.

Run before XcodeGen/SwiftPM/Xcode build inputs are enumerated. App builds only
copy the resulting JSON and receipt; the installed app never contacts GitHub.
No git clone at runtime and no package manifest/source execution here.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
import os

ORIGIN = 'https://github.com/chenkahana/suite-theme-catalog.git'
PAYLOAD = 'Sources/SuiteThemeCatalog/Resources/catalog.generated.json'


def require(predicate, message):
    if not predicate:
        raise ValueError(message)


def git(repo, *args):
    env = dict(os.environ, GIT_TERMINAL_PROMPT='0', GIT_CONFIG_NOSYSTEM='1',
               GIT_CONFIG_GLOBAL=os.devnull)
    # Do not pass GitHub, signing or other authenticated CI variables to this public fetch.
    allow = {k: env[k] for k in ('PATH','HOME','TMPDIR','SSL_CERT_FILE','SSL_CERT_DIR',
                                  'GIT_TERMINAL_PROMPT','GIT_CONFIG_NOSYSTEM','GIT_CONFIG_GLOBAL') if k in env}
    return subprocess.check_output(['git', '-C', repo, *args], env=allow)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def normalized(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2)+'\n').encode()


def unique(values):
    result = {}
    for k, v in values:
        require(k not in result, 'duplicate JSON field')
        result[k] = v
    return result


def verify_lock(lock):
    values = json.loads(lock.read_bytes(), object_pairs_hook=unique)
    require(values['version'] in (2,3) and len(values['pins']) == 1, 'unexpected Swift lock schema or dependency set')
    p = values['pins'][0]
    require(p['identity'] == 'suite-theme-catalog' and p['kind'] == 'remoteSourceControl' and p['location'] == ORIGIN,
            'only the reviewed read-only public package origin is allowed')
    require(set(p['state']) == {'revision','version'}, 'version tag and full commit are required (no branch or revision-only option)')
    rev, tag = p['state']['revision'], p['state']['version']
    require(re.fullmatch(r'[a-f0-9]{40}', rev) and re.fullmatch(r'1\.(0|[1-9]\d*)\.(0|[1-9]\d*)', tag),
            'unsupported commit ID or non-stable v1 artifact version')
    return rev, tag


def fetch(lock):
    rev, tag = verify_lock(lock)
    with TemporaryDirectory(prefix='suite-pinned-git-') as scratch:
        repo = Path(scratch)
        git(repo, 'init','--bare','--quiet')
        git(repo,'fetch','--quiet','--depth=1','--no-tags',ORIGIN,'refs/tags/'+tag)
        require(git(repo,'rev-parse','FETCH_HEAD^{commit}').decode().strip() == rev,
                'published Git tag does not resolve to Package.resolved revision')
        data = git(repo,'show',rev+':'+PAYLOAD)
        declared = git(repo,'show',rev+':CATALOG.sha256').decode().strip()
    require(len(data) <= 1024*1024 and declared == sha(data),'artifact checksum failed')
    value = json.loads(data, object_pairs_hook=unique)
    source = value.pop('sourceSHA256')
    require(source==sha(normalized(value)), 'invalid authored source digest')
    require(value['schemaVersion']==1 and value['colorSpace']=='sRGB' and len(value['presets'])>=6,
            'unsupported catalog contract')
    receipt = {'artifactVersion':tag,'gitRevision':rev,'catalogSourceSHA256':source,'artifactSHA256':declared}
    return data, normalized(receipt)


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--lock', type=Path, required=True)
    ap.add_argument('--resource', type=Path, required=True)
    ap.add_argument('--receipt', type=Path, required=True)
    args=ap.parse_args()
    require(args.resource!=args.receipt, 'resource and receipt must be distinct')
    data, receipt=fetch(args.lock)
    for path, content in ((args.resource,data),(args.receipt,receipt)):
        path.parent.mkdir(parents=True,exist_ok=True)
        require(path.parent.resolve()==path.parent.absolute() and not path.is_symlink(), 'staging path must not be redirected')
        path.write_bytes(content)
    print(receipt.decode().strip())


if __name__=='__main__':
    main()
