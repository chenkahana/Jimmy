#!/usr/bin/env python3
"""Read one synthetic Store attachment per unsigned leg; never print its bytes."""
import json
from pathlib import Path
import re
import sys

LEGS = (
    ('old', 'BEFORE', 'testSeedInstalledPilotForUpgrade'),
    ('new', 'AFTER', 'testInPlaceUpgradePreservesPilotAndStore'),
    ('off', 'OFF', 'testOrdinaryBuildDoesNotExposePreviewWithPriorOptIn'),
)
UUID = r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
RECEIPT = re.compile(rf'queue=({UUID}),({UUID});follow=({UUID}),({UUID});storedPreview=false')


class EvidenceError(Exception):
    pass


def read_leg(parent, kind, leg, test):
    directory = parent / (kind + '-receipts')
    manifest_path = directory / 'manifest.json'
    if not manifest_path.is_file():
        raise EvidenceError(f'{leg} RECEIPT_MANIFEST_MISSING')
    label = re.compile(rf'jimmy-combined-store-{leg}(?:_\d+_{UUID})?(?:\.(?:txt|text))?', re.I)
    try:
        manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
        if not isinstance(manifest, list):
            raise ValueError
        matches = []
        for row in manifest:
            identifier, attachments = row['testIdentifier'], row['attachments']
            if not isinstance(identifier, str) or not isinstance(attachments, list):
                raise ValueError
            for item in attachments:
                suggested = item.get('suggestedHumanReadableName')
                if isinstance(suggested, str) and label.fullmatch(suggested):
                    matches.append((identifier, item['exportedFileName']))
    except (AttributeError, KeyError, OSError, TypeError, ValueError):
        raise EvidenceError(f'{leg} RECEIPT_MANIFEST_MALFORMED') from None
    if not matches:
        raise EvidenceError(f'{leg} RECEIPT_MISSING')
    if len(matches) != 1:
        raise EvidenceError(f'{leg} RECEIPT_DUPLICATE')
    identifier, filename = matches[0]
    if identifier.removesuffix('()').split('/')[-2:] != ['PrivateHPRNativeProof', test]:
        raise EvidenceError(f'{leg} RECEIPT_WRONG_TEST')
    if not isinstance(filename, str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,180}', filename):
        raise EvidenceError(f'{leg} RECEIPT_MALFORMED')
    path = directory / filename
    try:
        if path.is_symlink() or not path.is_file() or not 1 <= path.stat().st_size <= 256:
            raise ValueError
        match = RECEIPT.fullmatch(path.read_text(encoding='utf-8').rstrip('\r\n'))
        if match is None:
            raise ValueError
        queue1, queue2, follow1, follow2 = (entry.upper() for entry in match.groups())
        if queue1 == queue2 or follow1 >= follow2:
            raise ValueError
    except (OSError, ValueError):
        raise EvidenceError(f'{leg} RECEIPT_MALFORMED') from None
    return (queue1, queue2, follow1, follow2)


def verify(parent):
    old, new, off = [read_leg(parent, *leg) for leg in LEGS]
    if old != new:
        raise EvidenceError('AFTER RECEIPT_MISMATCH')
    if old != off:
        raise EvidenceError('OFF RECEIPT_MISMATCH')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('RECEIPT_VERIFIER_ARGUMENT_ERROR')
    try:
        verify(Path(sys.argv[1]))
    except EvidenceError as exc:
        sys.exit(str(exc))
