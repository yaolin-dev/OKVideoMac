import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "OKVideoMac/macOS/OKVideoMac/Scripts"


class AndroidDeviceGuardTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.log = self.root / "adb-calls.jsonl"
        self.sdk = self.root / "sdk"
        adb = self.sdk / "platform-tools/adb"
        adb.parent.mkdir(parents=True)
        adb.write_text(f"#!{sys.executable}\n" + '''import json, os, sys
args = sys.argv[1:]
with open(os.environ['GUARD_TEST_LOG'], 'a') as out: out.write(json.dumps(args)+'\\n')
if args[-1:] == ['get-state']: print('device')
elif args[-3:] == ['emu', 'avd', 'name']: print(os.environ['GUARD_TEST_AVD']+'\\nOK')
elif args[-3:] == ['shell', 'getprop', 'sys.boot_completed']: print('1')
elif args == ['forward', '--list']: print(os.environ.get('GUARD_TEST_FORWARD', ''))
else: sys.exit(97)  # A mutating command must never be reached by these probes.
''')
        adb.chmod(0o700)
        self.env = dict(os.environ, ANDROID_SERIAL="emulator-5574", ANDROID_HOME=str(self.sdk),
                        ANDROID_SDK_ROOT=str(self.sdk), ANDROID_AVD_HOME=str(self.root / "avd"),
                        OKVIDEO_ANDROID_RUNTIME_DIR=str(self.root / "runtime"),
                        GUARD_TEST_LOG=str(self.log), GUARD_TEST_AVD="BearNoteReadingQA")
        self.env.pop("OKVIDEO_ANDROID_AVD_NAME", None)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def run_script(self, script, shell="zsh"):
        return subprocess.run([shell, str(script)], env=self.env, text=True, errors="replace", capture_output=True, timeout=10)

    def test_manual_runner_rejects_another_projects_device_before_mutation(self):
        result = self.run_script(SCRIPTS / "run-android-dex-bridge.sh")
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Refusing device", result.stderr)
        self.assertEqual([['-s', 'emulator-5574', 'get-state'],
                          ['-s', 'emulator-5574', 'emu', 'avd', 'name']], self.calls())

    def test_runtime_test_runner_rejects_the_wrong_avd_before_building(self):
        result = self.run_script(REPO / "OKVideoMac/Helpers/AndroidDexBridge/scripts/test-fongmi-runtime.sh", "bash")
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Refusing to run", result.stderr)
        self.assertEqual([['-s', 'emulator-5574', 'emu', 'avd', 'name']], self.calls())

    def test_manual_runner_requires_explicit_valid_emulator_serial(self):
        for serial in [None, "USB-device", "emulator-5555"]:
            with self.subTest(serial=serial):
                if serial is None: self.env.pop("ANDROID_SERIAL", None)
                else: self.env["ANDROID_SERIAL"] = serial
                result = self.run_script(SCRIPTS / "run-android-dex-bridge.sh")
                self.assertNotEqual(0, result.returncode)
                self.assertEqual([], self.calls())

    def test_foreign_forward_is_rejected_before_install_or_any_forward_change(self):
        scripts = self.root / "project/OKVideoMac/macOS/OKVideoMac/Scripts"
        scripts.mkdir(parents=True)
        for name in ["run-android-dex-bridge.sh", "verify-android-certificate.py", "android-bridge-signing.sha256"]:
            shutil.copyfile(SCRIPTS / name, scripts / name)
        apk = self.root / "project/OKVideoMac/Helpers/AndroidDexBridge/app/build/outputs/apk/release/app-release.apk"
        apk.parent.mkdir(parents=True)
        apk.write_bytes(b"isolated CLI orchestration fixture")
        signer = self.sdk / "build-tools/37.0.0/apksigner"
        signer.parent.mkdir(parents=True)
        pin = (scripts / "android-bridge-signing.sha256").read_text().strip()
        signer.write_text(f"#!{sys.executable}\nprint('V2 Signer: certificate SHA-256 digest: {pin}')\n")
        signer.chmod(0o700)
        self.env["GUARD_TEST_AVD"] = "OKVideoDexBridge"
        # The last port is occupied: no earlier port may be installed first.
        self.env["GUARD_TEST_FORWARD"] = "emulator-5556 tcp:16677 tcp:6677"
        result = self.run_script(scripts / "run-android-dex-bridge.sh")
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Refusing to replace", result.stderr)
        self.assertTrue(all("install" not in call and "--no-rebind" not in call and "--remove" not in call
                            and "wifi" not in call for call in self.calls()))


if __name__ == "__main__":
    unittest.main()
