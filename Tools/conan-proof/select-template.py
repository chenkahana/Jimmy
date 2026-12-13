"""Fail-closed structural checks for an isolated Simulator clone. No file contents are read."""
import json
import os
import sys
from pathlib import Path
from uuid import UUID


def matching(devices, platform):
    return [d for d in devices.get(platform, []) if d.get('isAvailable') is True
            and d.get('deviceTypeIdentifier') == 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro'
            and d.get('state') == 'Shutdown']


def data_path(d, root):
    uid = d['udid']
    if str(UUID(uid)).upper() != uid.upper():
        raise ValueError('invalid id')
    raw = Path(d['dataPath'])
    expected = root / uid / 'data'
    if raw.resolve(strict=True) != expected or not raw.is_dir():
        raise ValueError('unexpected data root')
    return expected


def pristine(data):
    # Only a catalog template with no boot record is eligible (checked by caller).
    # Don't open any simulator data; reject nonempty app/group and keychain roots.
    for rel in ('Containers/Data/Application', 'Containers/Bundle/Application',
                'Containers/Shared/AppGroup', 'Library/Keychains'):
        d = data / rel
        if d.resolve() != d or (d.exists() and (not d.is_dir() or next(d.iterdir(), None) is not None)):
            return False
    return True


def main(args):
    listing, platform, *verify = args
    devices = json.loads(Path(listing).read_text())['devices']
    root = (Path.home() / 'Library/Developer/CoreSimulator/Devices').resolve(strict=True)
    pool = matching(devices, platform)
    if not verify:
        for d in sorted(pool, key=lambda row: row['udid']):
            try:
                if not d.get('lastBootedAt') and pristine(data_path(d, root)):
                    print(d['udid'])
                    return 0
            except (KeyError, ValueError, OSError):
                continue
        return 1
    source, clone, before, expected_name = verify
    previous = json.loads(Path(before).read_text())['devices']
    old_ids = {d.get('udid', '').upper() for rows in previous.values() for d in rows}
    if clone.upper() == source.upper() or clone.upper() in old_ids:
        return 1
    original = next(d for d in pool if d['udid'] == source)
    copied = next(d for d in pool if d['udid'] == clone and d['name'] == expected_name)
    source_path, clone_path = data_path(original, root), data_path(copied, root)
    if original.get('lastBootedAt') or not pristine(source_path) or os.path.samefile(source_path, clone_path):
        return 1
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except (KeyError, OSError, ValueError, StopIteration):
        sys.exit(1)
