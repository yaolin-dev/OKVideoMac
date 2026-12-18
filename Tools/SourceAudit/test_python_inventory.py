import copy
import os
from pathlib import Path
import shutil
import tempfile
import unittest
from generate_sbom import spdx, cyclonedx
from python_inventory import REPO, python_inventory, verify_python_documents

APK_DIR = REPO / 'OKVideoMac/Helpers/AndroidDexBridge/app/build/outputs/apk/release'
APK = APK_DIR / ('app-release-unsigned.apk' if os.environ.get('OKVIDEO_INVENTORY_TEST_UNSIGNED') == '1'
                 else 'app-release.apk')


class PythonInventoryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temporary.cleanup)
        cls.app = Path(cls.temporary.name) / 'Fixture.app'
        resources = cls.app / 'Contents/Resources'
        resources.mkdir(parents=True)
        shutil.copyfile(APK, resources / 'AndroidDexBridge-release.apk')
        shutil.copytree(REPO / 'OKVideoMac/THIRD_PARTY_LICENSES/Python', resources / 'Legal/THIRD_PARTY_LICENSES/Python')
        cls.items = python_inventory(APK)
        cls.spdx = spdx('fixture', '1', cls.items, '2026-11-20T00:00:00Z', 'python-test')
        cls.cdx = cyclonedx('fixture', '1', cls.items, '2026-11-20T00:00:00Z', 'python-test')

    def test_final_apk_wheels_licenses_and_both_documents_match(self):
        self.assertEqual(len(self.items), 36)
        self.assertEqual(verify_python_documents(self.app, self.spdx, self.cdx), 36)

    def test_missing_component_and_forged_hash_are_rejected(self):
        missing = copy.deepcopy(self.spdx)
        missing['packages'].pop()
        with self.assertRaisesRegex(ValueError, 'missing'):
            verify_python_documents(self.app, missing, self.cdx)
        wrong = copy.deepcopy(self.cdx)
        wrong['components'][0]['hashes'][0]['content'] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'CycloneDX'):
            verify_python_documents(self.app, self.spdx, wrong)

    def test_changed_packaged_notice_is_rejected(self):
        path = self.app / 'Contents/Resources/Legal/THIRD_PARTY_LICENSES/Python/CPython-LICENSE.txt'
        saved = path.read_bytes()
        try:
            path.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'license'):
                verify_python_documents(self.app, self.spdx, self.cdx)
        finally:
            path.write_bytes(saved)


if __name__ == '__main__': unittest.main()
