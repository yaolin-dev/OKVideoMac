"""Bind Python SBOM entries to final APK bytes, pinned wheels and retained notices."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path
import sys
from urllib.parse import quote

REPO = Path(__file__).resolve().parents[2]
BRIDGE = REPO / 'OKVideoMac/Helpers/AndroidDexBridge'
sys.path.insert(0, str(BRIDGE / 'scripts'))
from python_runtime_archive import ASSETS, METADATA, read_zip, sha256, verify_payloads, verify_requirements


def python_inventory(apk: Path, app: Path | None = None) -> list[dict[str, str]]:
    runtime = BRIDGE / 'python-runtime'
    files = read_zip(apk)
    record = json.loads(files[METADATA])
    verify_payloads(files, record)
    requirements = json.loads((runtime / 'requirements.lock.json').read_text())
    verify_requirements(files, record, requirements, runtime / 'build/runtime-inputs')
    legal = REPO / 'OKVideoMac/THIRD_PARTY_LICENSES'
    notices = json.loads((runtime / 'licenses.lock.json').read_text())['components']
    for component in notices.values():
        for notice in component['notices']:
            if sha256((legal / notice['path']).read_bytes()) != notice['sha256']:
                raise ValueError('Python retained license checksum mismatch')
            if app is not None and sha256((app / 'Contents/Resources/Legal/THIRD_PARTY_LICENSES' / notice['path']).read_bytes()) != notice['sha256']:
                raise ValueError('Packaged Python license checksum mismatch')
    catalog = json.loads((REPO / 'ThirdParty/source-release-lock.json').read_text())['inputs']
    def source(filename, digest=None):
        matches = [item for item in catalog if item['filename'] == filename]
        if len(matches) != 1 or digest is not None and matches[0]['sha256'] != digest:
            raise ValueError('Python source-release input is missing or changed: ' + filename)
        return matches[0]
    result = []
    for item in requirements['packages']:
        source(item['cache_file'], item['sha256'])
        if 'source' in item:
            corresponding = source(item['source']['filename'], item['source']['sha256'])
            info = 'Corresponding source: ' + corresponding['url'] + '; SHA-256 ' + corresponding['sha256']
        else:
            info = 'Native build recipes and corresponding sources are retained in SOURCE_RELEASE_INDEX.json.'
        if item['name'] == 'chaquopy-libcxx':
            info += ' Package metadata retained; the library is replaced by the separately inventoried NDK 29 runtime.'
        if item['name'] == 'cryptography':
            info += ' Public OpenSSH format-marker representation adapted with pinned input/output hashes in python_runtime_archive.py; cryptographic behavior unchanged.'
        if item['name'] in ('pycryptodome', 'yapf'):
            info += ' Upstream self-test files omitted from the runtime; original wheel and source retained.'
        result.append({'name': 'Python-' + item['name'], 'version': item['version'],
            'license': notices[item['name']]['license'], 'purl': 'pkg:pypi/' + quote(item['name'], safe='') + '@' + item['version'],
            'source_url': item['url'], 'sha256': item['sha256'], 'source_info': info,
            'artifact': 'Verified wheel ' + item['file'] + '; runtime files checked across requirements-common.imy and requirements-arm64-v8a.imy'})
    source_lock = json.loads((runtime / 'native.lock.json').read_text())
    raw = (runtime / 'build/runtime-inputs/native-bundles/manifest.json').read_bytes()
    if sha256(raw) != source_lock['manifests']['native-bundles']['sha256']:
        raise ValueError('Python native manifest differs from source lock')
    native = json.loads(raw)['abis']['arm64-v8a']
    if native['sha256'] != record['native_archive_sha256']:
        raise ValueError('Python native provenance differs from packaged payload')
    stdlib = read_zip(files[ASSETS + 'stdlib-arm64-v8a.imy'])
    def payload(name):
        return files[name] if name in files else stdlib[name]
    definitions = {
        'python': ('CPython', 'PSF-2.0', ['lib/arm64-v8a/libpython3.10.so', ASSETS + 'stdlib-common.imy']),
        'openssl': ('OpenSSL', 'Apache-2.0', ['lib/arm64-v8a/libcrypto_python.so', 'lib/arm64-v8a/libssl_python.so']),
        'sqlite': ('SQLite', 'LicenseRef-Public-Domain', ['lib/arm64-v8a/libsqlite3_python.so']),
        'bzip2': ('bzip2', 'bzip2-1.0.6', [ASSETS + 'bootstrap-native/arm64-v8a/_bz2.cpython-310.so']),
        'libffi': ('libffi', 'MIT', [ASSETS + 'bootstrap-native/arm64-v8a/_ctypes.cpython-310.so']),
        'xz': ('liblzma', 'LicenseRef-Python-XZ', [ASSETS + 'bootstrap-native/arm64-v8a/_lzma.cpython-310.so']),
    }
    for name, (label, license_id, members) in definitions.items():
        upstream = native['inputs']['sources'][name]
        source(upstream['file'], upstream['sha256'])
        digest = sha256(json.dumps({member: sha256(payload(member)) for member in members}, sort_keys=True, separators=(',', ':')).encode())
        result.append({'name': 'Python-runtime-' + label, 'version': upstream['version'], 'license': license_id,
            'purl': 'pkg:generic/Python-runtime-' + label + '@' + upstream['version'],
            'sha256': digest, 'source_url': upstream['url'],
            'source_info': 'SHA-256 of the canonical member/hash manifest, binding the packaged native bytes. Source archive SHA-256 ' + upstream['sha256'],
            'artifact': ', '.join(members)})
    result.append({'name': 'Python-runtime-NDK-libcxx', 'version': record['cxx_provenance']['ndk'],
        'license': 'Apache-2.0 WITH LLVM-exception', 'purl': 'pkg:generic/Android-NDK-libcxx@' + record['cxx_provenance']['ndk'],
        'sha256': record['cxx_sha256'], 'source_url': 'https://android.googlesource.com/toolchain/llvm-project/',
        'artifact': 'requirements-common.imy!/chaquopy/lib/libc++_shared.so',
        'source_info': 'Relinked from hash-pinned NDK static archives; recipe and input hashes are retained in python-runtime/cxx-inputs.lock.json.'})
    result.append({'name': 'FongMi-Python-host', 'version': record['upstream'], 'license': 'GPL-3.0-only',
        'purl': 'pkg:generic/FongMi-Python-host@' + record['upstream'],
        'sha256': sha256(files[ASSETS + 'app.imy']), 'source_url': 'https://github.com/FongMi/TV/tree/' + record['upstream'] + '/chaquo',
        'artifact': 'assets/chaquopy/app.imy and adapted com.fongmi.chaquo Java host',
        'source_info': 'Local adaptations and original upstream hashes retained in python/upstream-lock.json.'})
    return result


def verify_python_documents(app: Path, spdx: dict, cdx: dict) -> int:
    expected = python_inventory(app / 'Contents/Resources/AndroidDexBridge-release.apk', app)
    for item in expected:
        packages = [p for p in spdx['packages'] if p['name'] == item['name']]
        components = [p for p in cdx['components'] if p['name'] == item['name']]
        if len(packages) != 1 or len(components) != 1:
            raise ValueError('Python SBOM component missing or duplicated')
        package, component = packages[0], components[0]
        if (package['versionInfo'] != item['version'] or package['licenseDeclared'] != item['license']
                or package['licenseConcluded'] != item['license'] or package.get('sourceInfo') != item['source_info']
                or package.get('checksums') != [{'algorithm':'SHA256','checksumValue':item['sha256']}]
                or package['downloadLocation'] != item['source_url']):
            raise ValueError('Python SPDX component mismatch')
        properties = {p['name']:p['value'] for p in component.get('properties', [])}
        license_value = item['license']
        licenses = ([{'expression':license_value}] if any(marker in license_value for marker in (' AND ', ' OR ', ' WITH ')) else
                    [{'license':{'name':license_value}}] if license_value.startswith('LicenseRef-') else [{'license':{'id':license_value}}])
        if (component['version'] != item['version'] or component.get('purl') != item['purl']
                or component.get('hashes') != [{'alg':'SHA-256','content':item['sha256']}]
                or component.get('licenses') != licenses or properties.get('okvideomac:source-info') != item['source_info']
                or properties.get('okvideomac:source-url') != item['source_url']):
            raise ValueError('Python CycloneDX component mismatch')
    return len(expected)
