import copy
from pathlib import Path
import shutil
import tempfile
import unittest

from javascript_inventory import REPO, javascript_inventory, verify_javascript_documents
from generate_sbom import cyclonedx, spdx


class JavaScriptInventoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="okvideo-js-sbom-")
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / "Fixture.app"
        self.resources = self.app / "Contents/Resources"
        self.resources.mkdir(parents=True)
        source = REPO / "OKVideoMac/macOS/OKVideoMac/Resources/JavaScriptSyntax"
        self.asset = self.resources / "okvideo-acorn.js"
        shutil.copyfile(source / self.asset.name, self.asset)
        self.license = self.resources / "Legal/THIRD_PARTY_LICENSES/Acorn-MIT.txt"
        self.license.parent.mkdir(parents=True)
        shutil.copyfile(source / "Acorn-LICENSE.txt", self.license)

    def documents(self):
        rows = javascript_inventory(self.app)
        return (spdx("Fixture", "1", rows, "2026-11-20T00:00:00Z", "fixture"),
                cyclonedx("Fixture", "1", rows, "2026-11-20T00:00:00Z", "fixture"))

    def test_source_archive_license_and_both_sbom_formats_match(self):
        mac, cdx = self.documents()
        self.assertEqual(verify_javascript_documents(self.app, mac, cdx), {"Contents/Resources/okvideo-acorn.js"})

    def test_modified_or_duplicate_runtime_source_is_rejected(self):
        original = self.asset.read_bytes()
        self.asset.write_bytes(original + b"\n// changed")
        with self.assertRaises(SystemExit): javascript_inventory(self.app)
        self.asset.write_bytes(original)
        duplicate = self.resources / "JavaScriptSyntax" / self.asset.name
        duplicate.parent.mkdir()
        duplicate.write_bytes(original)
        with self.assertRaises(SystemExit): javascript_inventory(self.app)

    def test_missing_license_and_forged_sbom_are_rejected(self):
        mac, cdx = self.documents()
        changed = copy.deepcopy(mac)
        changed["packages"][0]["versionInfo"] = "other"
        with self.assertRaises(SystemExit): verify_javascript_documents(self.app, changed, cdx)
        changed = copy.deepcopy(cdx)
        changed["components"][0]["hashes"][0]["content"] = "0" * 64
        with self.assertRaises(SystemExit): verify_javascript_documents(self.app, mac, changed)
        self.license.unlink()
        with self.assertRaises(SystemExit): javascript_inventory(self.app)


if __name__ == "__main__": unittest.main()
