import hashlib
import importlib.util
import io
import json
from pathlib import Path
import stat
import struct
import tempfile
import unittest
import warnings
import zipfile

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('python_runtime_archive', ROOT / 'OKVideoMac/Helpers/AndroidDexBridge/scripts/python_runtime_archive.py')
archive = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archive)


def elf():
    data = bytearray(512)
    data[:6] = b'\x7fELF\x02\x01'
    struct.pack_into('<H', data, 18, 183)
    struct.pack_into('<Q', data, 32, 64)
    struct.pack_into('<HH', data, 54, 56, 3)
    struct.pack_into('<IIQQQQQQ', data, 64, 1, 6, 0, 0, 0, 512, 16384, 16384)
    struct.pack_into('<IIQQQQQQ', data, 120, 2, 6, 256, 256, 256, 80, 80, 8)
    struct.pack_into('<IIQQQQQQ', data, 176, 0x6474e552, 4, 0, 0, 0, 512, 16384, 1)
    strings = b'\0libpython3.10.so\0libc.so\0'
    for index, pair in enumerate([(5, 384), (10, len(strings)), (14, 1), (1, strings.index(b'libc.so')), (0, 0)]):
        struct.pack_into('<qQ', data, 256 + 16 * index, *pair)
    data[384:384 + len(strings)] = strings
    return bytes(data)


class PythonRuntimeArchiveTests(unittest.TestCase):
    def fixture_payload(self):
        helpers = {'app.py': b'answer = 42\n'}
        cxx = elf()
        files = {f'lib/{archive.ABI}/{name}': elf() for name in archive.LIBRARIES}
        files[archive.ASSETS + 'app.imy'] = archive.zip_bytes(helpers)
        files[archive.ASSETS + 'requirements-common.imy'] = archive.zip_bytes({'chaquopy/lib/libc++_shared.so': cxx})
        build = {'python_version': '3.10', 'assets': {name[len(archive.ASSETS):]: hashlib.sha1(data).hexdigest()
                 for name, data in files.items() if name.startswith(archive.ASSETS)}}
        files[archive.ASSETS + 'build.json'] = json.dumps(build).encode()
        record = {'schema': 1, 'upstream': archive.UPSTREAM, 'python': '3.10.22', 'chaquopy': '17.2.0', 'abi': archive.ABI,
                  'cxx_sha256': archive.sha256(cxx), 'cxx_provenance': {'output_sha256': archive.sha256(cxx)},
                  'helpers': {name: archive.sha256(data) for name, data in helpers.items()},
                  'payloads': {('jni/' + name[4:] if name.startswith('lib/') else name): archive.sha256(data)
                               for name, data in files.items()}}
        return files, record

    def test_packaged_payload_rejects_restrip_tampering_and_extra_assets(self):
        files, record = self.fixture_payload()
        self.assertEqual(archive.verify_payloads(files, record)['native_libraries'], 10)
        for name in [f'lib/{archive.ABI}/libchaquopy_java.so', archive.ASSETS + 'app.imy']:
            altered = {**files, name: files[name] + b'extra'}
            with self.assertRaisesRegex(ValueError, 'checksum'): archive.verify_payloads(altered, record)
        with self.assertRaisesRegex(ValueError, 'inventory'):
            archive.verify_payloads({**files, archive.ASSETS + 'unexpected.py': b'x'}, record)
        del files[f'lib/{archive.ABI}/libpython3.so']
        with self.assertRaisesRegex(ValueError, 'inventory'): archive.verify_payloads(files, record)

    def test_packaged_payload_rejects_wrong_runtime_and_helper_identity(self):
        files, record = self.fixture_payload()
        with self.assertRaisesRegex(ValueError, 'identity'):
            archive.verify_payloads(files, {**record, 'python': '3.10.1'})
        with self.assertRaisesRegex(ValueError, 'helpers'):
            archive.verify_payloads(files, {**record, 'helpers': {'app.py': '0' * 64}})

    def test_zip_is_deterministic_and_roundtrips_empty_files(self):
        files = {'b/module.py': b'answer = 42\n', 'a.py': b''}
        first = archive.zip_bytes(files)
        self.assertEqual(first, archive.zip_bytes(dict(reversed(list(files.items())))))
        self.assertEqual(archive.read_zip(first), files)

    def test_zip_rejects_traversal_duplicates_and_symlinks(self):
        for name in ['../escape', '/absolute', 'x/../escape', 'a\\b', 'a//b', 'C:/file']:
            with self.assertRaises(ValueError): archive.read_zip(archive.zip_bytes({name: b'value'}))
        for linked in [True, False]:
            result = io.BytesIO()
            with warnings.catch_warnings(), zipfile.ZipFile(result, 'w') as output:
                warnings.simplefilter('ignore', UserWarning)
                item = zipfile.ZipInfo('module.py')
                if linked: item.external_attr = (stat.S_IFLNK | 0o777) << 16
                output.writestr(item, 'value')
                if not linked: output.writestr('module.py', 'other')
            with self.assertRaises(ValueError): archive.read_zip(result.getvalue())

    def test_elf_checks_abi_load_relro_and_dynamic_identity(self):
        valid = elf()
        self.assertEqual(archive.elf_metadata(valid), {'needed': ['libc.so'], 'soname': 'libpython3.10.so'})
        for offset, format, value in [(18, '<H', 62), (64 + 48, '<Q', 4096),
                                      (176 + 40, '<Q', 16383), (32, '<Q', 500),
                                      (256 + 8, '<Q', 10000)]:
            invalid = bytearray(valid)
            struct.pack_into(format, invalid, offset, value)
            with self.assertRaises(ValueError): archive.elf_metadata(invalid)

    def test_asset_hashes_reject_stale_and_missing_content(self):
        files = {archive.ASSETS + 'app.imy': b'helper'}
        build = {'python_version': '3.10', 'assets': {'app.imy': hashlib.sha1(b'helper').hexdigest()}}
        files[archive.ASSETS + 'build.json'] = json.dumps(build).encode()
        self.assertEqual(archive.asset_build(files), build)
        files[archive.ASSETS + 'app.imy'] = b'changed'
        with self.assertRaises(ValueError): archive.asset_build(files)
        del files[archive.ASSETS + 'app.imy']
        with self.assertRaises(KeyError): archive.asset_build(files)

    def test_native_inputs_require_exact_inventory_producer_and_hashes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); directory = root / 'native-bundles'; directory.mkdir()
            files = {f'jni/{archive.ABI}/{name}': elf() for name in archive.LIBRARIES}
            data = archive.zip_bytes(files)
            (directory / 'fixture.zip').write_bytes(data)
            producer = {'repository': 'fixture/runtime', 'tag': 'v1', 'commit': 'a' * 40}
            report = {'abi': archive.ABI, 'inputs': {'chaquopyVersion': '17.2.0'}, 'file': 'fixture.zip',
                      'sha256': archive.sha256(data), 'libraries': [{'path': p, 'sha256': archive.sha256(v)} for p, v in files.items()]}
            manifest = json.dumps({'producer': producer, 'abis': {archive.ABI: report}}).encode()
            (directory / 'manifest.json').write_bytes(manifest)
            lock = {**producer, 'manifests': {'native-bundles': {'sha256': archive.sha256(manifest)}}}
            self.assertEqual(archive.native_inputs(root, lock)[0], files)
            wrong = {**lock, 'commit': 'b' * 40}
            with self.assertRaisesRegex(ValueError, 'producer'): archive.native_inputs(root, wrong)
            (directory / 'fixture.zip').write_bytes(archive.zip_bytes({**files, 'unexpected.so': elf()}))
            with self.assertRaisesRegex(ValueError, 'checksum'): archive.native_inputs(root, lock)


if __name__ == '__main__': unittest.main()
