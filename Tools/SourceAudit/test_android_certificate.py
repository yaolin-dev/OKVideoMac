import hashlib
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "OKVideoMac/macOS/OKVideoMac/Scripts/verify-android-certificate.py"
spec = importlib.util.spec_from_file_location("android_certificate", SCRIPT)
certificate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(certificate)


class AndroidCertificateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.tool = self.root / "apksigner"
        self.pin = hashlib.sha256(b"test signer identity").hexdigest()

    def verifier(self, output, status=0):
        self.tool.write_text(f"#!{sys.executable}\nimport sys\nprint({output!r})\nsys.exit({status})\n")
        self.tool.chmod(0o700)
        return str(self.tool)

    def test_legacy_and_scheme_labels_identify_the_same_certificate(self):
        for prefix in ["Signer #1", "V2 Signer:", "V3.1 Signer:"]:
            with self.subTest(prefix=prefix):
                report = f"{prefix} certificate SHA-256 digest: {self.pin}"
                self.assertEqual(self.pin, certificate.verify(self.verifier(report), "fixture.apk", self.pin))

    def test_failed_signature_verification_never_accepts_a_matching_report(self):
        report = f"V2 Signer: certificate SHA-256 digest: {self.pin}"
        with self.assertRaises(subprocess.CalledProcessError):
            certificate.verify(self.verifier(report, 1), "fixture.apk", self.pin)

    def test_missing_malformed_or_additional_signer_is_rejected(self):
        valid = f"V2 Signer: certificate SHA-256 digest: {self.pin}"
        for report in ["", "Verified", "V2 Signer: certificate SHA-256 digest: invalid",
                       "Signer #1 certificate SHA-256 digest: " + "0" * 64,
                       valid + "\nV3 Signer: certificate SHA-256 digest: " + "0" * 64]:
            with self.subTest(report=report), self.assertRaises(ValueError):
                certificate.verify(self.verifier(report), "fixture.apk", self.pin)

    def test_invalid_pin_fails_before_launching_any_verifier(self):
        with self.assertRaises(ValueError):
            certificate.verify(str(self.root / "nonexistent-tool"), "fixture.apk", "invalid")


if __name__ == "__main__":
    unittest.main()
