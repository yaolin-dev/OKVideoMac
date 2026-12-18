#!/usr/bin/env python3
"""Verify the final APK's Python runtime against the checked source and inputs."""
import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[4]
BRIDGE = ROOT / 'OKVideoMac/Helpers/AndroidDexBridge'
sys.path.insert(0, str(BRIDGE / 'scripts'))
from python_runtime_archive import METADATA, read_zip, sha256, verify_payloads, verify_requirements


def verify(apk):
    files = read_zip(apk)
    record = json.loads(files[METADATA])
    result = verify_payloads(files, record)
    result.update(verify_requirements(files, record,
        json.loads((BRIDGE / 'python-runtime/requirements.lock.json').read_text()),
        BRIDGE / 'python-runtime/build/runtime-inputs'))
    helpers = BRIDGE / 'python/src/main/python'
    expected = {p.relative_to(helpers).as_posix(): sha256(p.read_bytes())
                for p in helpers.rglob('*.py') if '__pycache__' not in p.parts}
    if record['helpers'] != expected:
        raise ValueError('Python APK was built with different helper sources')
    cxx = json.loads((BRIDGE / 'python-runtime/cxx-inputs.lock.json').read_text())
    if any(record['cxx_provenance'].get(key) != value for key, value in cxx.items()):
        raise ValueError('Python C++ inputs differ from the source lock')
    lock = json.loads((BRIDGE / 'python-runtime/native.lock.json').read_text())
    manifest = (BRIDGE / 'python-runtime/build/runtime-inputs/native-bundles/manifest.json').read_bytes()
    if sha256(manifest) != lock['manifests']['native-bundles']['sha256']:
        raise ValueError('Python native input manifest differs from the source lock')
    if record['native_archive_sha256'] != json.loads(manifest)['abis']['arm64-v8a']['sha256']:
        raise ValueError('Python native archive differs from the source lock')
    print('Android Python verified: ' + json.dumps(result, sort_keys=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('apk', type=Path)
    verify(parser.parse_args().apk)
