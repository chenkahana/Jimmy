import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('verify_receipts', Path(__file__).with_name('verify-receipts.py'))
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)
IDS = [f'00000000-0000-0000-0000-{i:012d}' for i in range(1, 5)]
RECEIPT = f'queue={IDS[0]},{IDS[1]};follow={IDS[2]},{IDS[3]};storedPreview=false'


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        for kind, leg, test in verifier.LEGS:
            directory = self.root / (kind + '-receipts')
            directory.mkdir()
            (directory / 'payload.txt').write_text(RECEIPT)
            self.manifest(kind, [{'testIdentifier': f'PrivateHPRNativeProof/{test}()', 'attachments': [
                {'suggestedHumanReadableName': f'jimmy-combined-store-{leg}_0_{IDS[0]}.txt', 'exportedFileName': 'payload.txt'}]}])

    def manifest(self, kind, rows):
        (self.root / (kind+'-receipts') / 'manifest.json').write_text(json.dumps(rows))

    def assert_error(self, error):
        with self.assertRaisesRegex(verifier.EvidenceError, '^' + error + '$'):
            verifier.verify(self.root)

    def test_valid(self):
        verifier.verify(self.root)

    def test_missing(self):
        self.manifest('old', [])
        self.assert_error('BEFORE RECEIPT_MISSING')

    def test_duplicate_even_when_identical(self):
        file = self.root / 'old-receipts/manifest.json'
        manifest = json.loads(file.read_text())
        manifest[0]['attachments'] *= 2
        self.manifest('old', manifest)
        self.assert_error('BEFORE RECEIPT_DUPLICATE')

    def test_malformed(self):
        (self.root / 'old-receipts/payload.txt').write_text(RECEIPT + ';unexpected=true')
        self.assert_error('BEFORE RECEIPT_MALFORMED')

    def test_wrong_test_identity(self):
        file = self.root / 'new-receipts/manifest.json'
        file.write_text(file.read_text().replace('testInPlaceUpgradePreservesPilotAndStore', 'testSomethingElse'))
        self.assert_error('AFTER RECEIPT_WRONG_TEST')

    def test_upgrade_queue_order_mismatch(self):
        (self.root / 'new-receipts/payload.txt').write_text(RECEIPT.replace(','.join(IDS[:2]), ','.join(IDS[1::-1])))
        self.assert_error('AFTER RECEIPT_MISMATCH')

    def test_flag_off_queue_mismatch(self):
        (self.root / 'off-receipts/payload.txt').write_text(RECEIPT.replace(IDS[0], IDS[3]))
        self.assert_error('OFF RECEIPT_MISMATCH')


if __name__ == '__main__':
    unittest.main()
