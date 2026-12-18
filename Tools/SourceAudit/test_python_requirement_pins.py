import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('python_inputs', ROOT / 'OKVideoMac/Helpers/AndroidDexBridge/scripts/prepare-python-runtime.py')
inputs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inputs)


class PythonRequirementPinsTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        inputs.CACHE = self.root / 'cache'
        inputs.CACHE.mkdir()
        inputs.OFFLINE = True
        self.runtime = self.root / 'runtime'
        self.runtime.mkdir()
        self.output = self.root / 'inputs'
        self.output.mkdir()
        self.data = b'verified wheel fixture'
        self.item = {'name': 'fixture', 'version': '1.0', 'kind': 'dependencies', 'file': 'fixture-1.0.whl',
                     'url': 'https://fixture.invalid/fixture-1.0.whl', 'sha256': inputs.digest(self.data),
                     'cache_file': 'Python-wheel-fixture-1.0.whl'}
        self.write([self.item])

    def write(self, packages):
        (self.runtime / 'requirements.lock.json').write_text(json.dumps({'schema': 1, 'packages': packages}))
        (self.runtime / 'requirements.txt').write_text(''.join(p['name'] + '==' + p['version'] + '\n' for p in packages))
        (self.runtime / 'requirements.lock.txt').write_text(''.join(p['name'] + '==' + p['version'] + ' --hash=sha256:' + p['sha256'] + '\n' for p in packages))

    def test_offline_cache_populates_and_repairs_changed_inputs(self):
        (inputs.CACHE / self.item['cache_file']).write_bytes(self.data)
        self.assertEqual(inputs.sync_requirements(self.runtime, self.output), 1)
        wheel = self.output / 'dependencies' / self.item['file']
        self.assertEqual(wheel.read_bytes(), self.data)
        wheel.write_bytes(b'wrong')
        self.assertEqual(inputs.sync_requirements(self.runtime, self.output), 1)
        self.assertEqual(wheel.read_bytes(), self.data)

    def test_offline_missing_or_damaged_cache_never_downloads(self):
        for exists in [False, True]:
            if exists: (inputs.CACHE / self.item['cache_file']).write_bytes(b'wrong')
            with self.assertRaisesRegex(ValueError, 'not cached'):
                inputs.sync_requirements(self.runtime, self.output)
        self.assertFalse((self.output / 'dependencies').exists())

    def test_requirement_version_or_hash_drift_is_rejected(self):
        for filename in ['requirements.txt', 'requirements.lock.txt']:
            self.write([self.item])
            (self.runtime / filename).write_text('fixture==2.0\n')
            with self.assertRaisesRegex(ValueError, 'differ'):
                inputs.sync_requirements(self.runtime, self.output)

    def test_duplicate_packages_and_path_escape_are_rejected(self):
        for packages in [[self.item, self.item], [{**self.item, 'cache_file': '../escape'}],
                         [{**self.item, 'file': '/tmp/escape'}], [{**self.item, 'kind': '../outside'}]]:
            self.write(packages)
            with self.assertRaises(ValueError): inputs.sync_requirements(self.runtime, self.output)


if __name__ == '__main__': unittest.main()
