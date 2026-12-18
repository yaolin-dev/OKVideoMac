"""Prepare the pinned FongMi Python payload for a bundled Android runtime.

The transformation follows TV 5bf18d6's PreparePythonAarTask. The Python-only
C++ runtime is relinked from pinned NDK archives with 16 KB LOAD/RELRO pages.
All native payloads, including those nested in .imy files, are checked here.
"""
from __future__ import annotations

import hashlib
import io
import json
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile
import zipfile

ABI = 'arm64-v8a'
ASSETS = 'assets/chaquopy/'
LIBRARIES = {
    'libchaquopy_java.so', 'libcrypto_chaquopy.so', 'libcrypto_python.so',
    'libpython3.10.so', 'libpython3.so', 'libsqlite3_chaquopy.so',
    'libsqlite3_python.so', 'libssl_chaquopy.so', 'libssl_python.so',
}
METADATA = 'assets/okvideo-python-runtime.json'
UPSTREAM = '5bf18d6ae8b0ccd9b753ef98f932838de2eb7254'
SSH_MODULE = 'cryptography/hazmat/primitives/serialization/ssh.py'
SSH_ADAPTATION = {
    'path': SSH_MODULE,
    'input_sha256': '162b177bf9d429d3c67ea10d5612a99a86b399a23ca87f067be5466dcd1dca4c',
    'output_sha256': '6ea5adf3d5d00e77a798c2df1abbe655846e553c0aaf09b0753421d44e0e1ff7',
    'reason': 'Express the public OpenSSH format marker as concatenated bytes; no key material or cryptographic behavior changes.',
}
OMITTED_TESTS = ('yapftests/', 'Crypto/SelfTest/')


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def adapt_ssh_marker(data):
    # This is a public format label, never a private key. Pin the complete
    # upstream source and result so dependency updates cannot silently inherit
    # this representation-only adaptation. Real test keys are removed with
    # Crypto/SelfTest, never transformed or hidden in the runtime.
    if sha256(data) != SSH_ADAPTATION['input_sha256']:
        raise ValueError('OpenSSH source adaptation input mismatch')
    marker = b'OPENSSH PRIVATE KEY'
    before = b'_SK_START = b"-----BEGIN ' + marker + b'-----"'
    after = b'_SK_START = b"-----BEGIN " + b"' + marker + b'" + b"-----"'
    if data.count(before) != 1:
        raise ValueError('OpenSSH source adaptation marker mismatch')
    result = data.replace(before, after)
    if sha256(result) != SSH_ADAPTATION['output_sha256']:
        raise ValueError('OpenSSH source adaptation output mismatch')
    return result


def read_zip(source):
    result = {}
    names = set()
    total = 0
    with zipfile.ZipFile(io.BytesIO(source) if isinstance(source, bytes) else source) as archive:
        if len(archive.infolist()) > 20000:
            raise ValueError('Too many Python archive entries')
        for item in archive.infolist():
            name = item.filename.rstrip('/') if item.is_dir() else item.filename
            if not name or any(p in ('', '.', '..') or ':' in p for p in name.split('/')) or '\\' in name:
                raise ValueError('Unsafe Python archive path')
            if name in names or stat.S_ISLNK(item.external_attr >> 16):
                raise ValueError('Duplicate or linked Python archive entry')
            names.add(name)
            if item.is_dir():
                continue
            total += item.file_size
            if item.file_size > 128 * 1024 * 1024 or total > 512 * 1024 * 1024:
                raise ValueError('Python archive size limit exceeded')
            result[name] = archive.read(item)
    return result


def zip_bytes(files):
    result = io.BytesIO()
    with zipfile.ZipFile(result, 'w', compression=zipfile.ZIP_STORED) as archive:
        for name, data in sorted(files.items()):
            item = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            item.external_attr = (stat.S_IFREG | 0o644) << 16
            archive.writestr(item, data)
    return result.getvalue()


def elf_metadata(data):
    if len(data) < 64 or data[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', data, 18)[0] != 183:
        raise ValueError('Python native library must be arm64 ELF')
    offset = struct.unpack_from('<Q', data, 32)[0]
    stride, count = struct.unpack_from('<HH', data, 54)
    if stride < 56 or not 0 < count <= 1024 or offset + stride * count > len(data):
        raise ValueError('Invalid ELF program headers')
    loads, dynamic = [], None
    for index in range(count):
        kind, flags, start, address, _, size, memory, alignment = struct.unpack_from('<IIQQQQQQ', data, offset + stride * index)
        if start + size > len(data):
            raise ValueError('ELF segment exceeds file')
        if kind == 1:
            if alignment < 16384 or alignment & (alignment - 1) or (address - start) % 16384:
                raise ValueError('Python ELF LOAD is not 16 KB aligned')
            loads.append((start, address, size))
        if kind == 0x6474e552 and (address + memory) % 16384:
            raise ValueError('Python ELF RELRO is not 16 KB aligned')
        if kind == 2:
            dynamic = (start, size)
    if not loads or dynamic is None:
        raise ValueError('Python ELF has no loadable dynamic payload')
    tags = []
    for position in range(dynamic[0], dynamic[0] + dynamic[1] - 15, 16):
        tag, value = struct.unpack_from('<qQ', data, position)
        if tag == 0:
            break
        tags.append((tag, value))
    table = dict(tags)
    if 5 not in table or 10 not in table:
        raise ValueError('ELF dynamic string table missing')
    starts = [start + table[5] - address for start, address, size in loads
              if address <= table[5] and table[5] + table[10] <= address + size]
    if len(starts) != 1:
        raise ValueError('Invalid ELF dynamic string table')
    strings = data[starts[0]:starts[0] + table[10]]
    def string(index):
        end = strings.find(b'\0', index)
        if not 0 <= index < len(strings) or end < index:
            raise ValueError('Invalid ELF string reference')
        return strings[index:end].decode('ascii')
    section_offset = struct.unpack_from('<Q', data, 40)[0]
    section_stride, section_count, names_index = struct.unpack_from('<HHH', data, 58)
    if section_count:
        if section_stride < 64 or section_offset + section_stride * section_count > len(data) or names_index >= section_count:
            raise ValueError('Invalid ELF section headers')
        names_header = section_offset + section_stride * names_index
        names_offset, names_size = struct.unpack_from('<QQ', data, names_header + 24)
        if names_offset + names_size > len(data):
            raise ValueError('Invalid ELF section string table')
        names = data[names_offset:names_offset + names_size]
        for index in range(section_count):
            name = struct.unpack_from('<I', data, section_offset + section_stride * index)[0]
            end = names.find(b'\0', name)
            if not 0 <= name < len(names) or end < name:
                raise ValueError('Invalid ELF section name')
            if names[name:end].startswith((b'.debug_', b'.zdebug_')):
                raise ValueError('Python Release native library contains debug sections')
    needed = [string(value) for tag, value in tags if tag == 1]
    soname = string(table[14]) if 14 in table else None
    if any(re.fullmatch(r'[A-Za-z0-9_.+-]+', name) is None for name in needed + ([soname] if soname is not None else [])):
        raise ValueError('Invalid ELF library name')
    return {'needed': needed, 'soname': soname}


def is_native(name):
    return re.search(r'\.so(?:\.\d+)*$', name) is not None


def native_inputs(directory, lock):
    manifest_path = directory / 'native-bundles/manifest.json'
    raw = manifest_path.read_bytes()
    if sha256(raw) != lock['manifests']['native-bundles']['sha256']:
        raise ValueError('Python native manifest checksum mismatch')
    manifest = json.loads(raw)
    if any(manifest['producer'][key] != lock[key] for key in ('repository', 'tag', 'commit')):
        raise ValueError('Python native producer mismatch')
    report = manifest['abis'][ABI]
    if report['abi'] != ABI or report['inputs']['chaquopyVersion'] != '17.2.0':
        raise ValueError('Python native ABI/API mismatch')
    raw = (directory / 'native-bundles' / report['file']).read_bytes()
    if sha256(raw) != report['sha256']:
        raise ValueError('Python native archive checksum mismatch')
    files = read_zip(raw)
    if set(files) != {item['path'] for item in report['libraries']}:
        raise ValueError('Python native inventory mismatch')
    if {name for name in files if name.startswith('jni/')} != {f'jni/{ABI}/{name}' for name in LIBRARIES}:
        raise ValueError('Python JNI inventory mismatch')
    for item in report['libraries']:
        data = files[item['path']]
        if sha256(data) != item['sha256']:
            raise ValueError('Python native library checksum mismatch')
        elf_metadata(data)
    return files, report


def asset_build(files):
    build = json.loads(files[ASSETS + 'build.json'])
    if build['python_version'] != '3.10':
        raise ValueError('Unsupported Python interpreter version')
    for path, expected in build['assets'].items():
        if hashlib.sha1(files[ASSETS + path]).hexdigest() != expected:
            raise ValueError('Python asset hash mismatch: ' + path)
    return build


def prepare(input_archive, output_archive, inputs, lock_file, helpers, patchelf, cxx_library, cxx_provenance):
    if input_archive.resolve() == output_archive.resolve():
        raise ValueError('Python output must not replace its input')
    lock = json.loads(lock_file.read_text())
    native, report = native_inputs(inputs, lock)
    cxx_bytes = cxx_library.read_bytes()
    cxx_record = json.loads(cxx_provenance.read_text())
    if cxx_record['output_sha256'] != sha256(cxx_bytes) or elf_metadata(cxx_bytes)['soname'] != 'libc++_shared.so':
        raise ValueError('Python C++ runtime provenance mismatch')
    files = read_zip(input_archive)
    build = asset_build(files)
    # Match FongMi's native SONAME adaptation using an actual ELF editor.
    # No ABI headers or segment layouts are patched by byte offsets here.
    version = subprocess.check_output([str(patchelf), '--version'], text=True).strip()
    if version != 'patchelf 0.19.3':
        raise ValueError('Pinned PatchELF 0.19.3 is required')
    with tempfile.TemporaryDirectory(prefix='okvideo-python-soname-') as temporary:
        library = Path(temporary) / 'libpython3.10.so'
        library.write_bytes(native[f'jni/{ABI}/libpython3.10.so'])
        subprocess.run([str(patchelf), '--page-size', '16384', '--set-soname', library.name, str(library)], check=True)
        patched = library.read_bytes()
        if elf_metadata(patched)['soname'] != library.name:
            raise ValueError('Python SONAME adaptation failed')
        native[f'jni/{ABI}/libpython3.10.so'] = patched
    for name in list(files):
        if name == 'classes.jar' or name == 'proguard.txt' or name.startswith('libs/'):
            del files[name]
        elif name.startswith('jni/'):
            if name not in native:
                raise ValueError('Unexpected Python JNI library')
            files[name] = native[name]
        elif name.startswith(ASSETS + f'bootstrap-native/{ABI}/') and is_native(name):
            key = 'bridge/chaquopy.so' if name.endswith('/java/chaquopy.so') else 'dynload/' + name.rsplit('/', 1)[-1]
            files[name] = native[key]
    stdlib_name = ASSETS + f'stdlib-{ABI}.imy'
    stdlib = read_zip(files[stdlib_name])
    for name in stdlib:
        if is_native(name):
            stdlib[name] = native['dynload/' + name.rsplit('/', 1)[-1]]
    files[stdlib_name] = zip_bytes(stdlib)
    cxx = []
    for name in ('requirements-common.imy', f'requirements-{ABI}.imy'):
        entries = read_zip(files[ASSETS + name])
        for path in list(entries):
            # pip's local file origins expose the build machine's directory.
            # They are build metadata, not importable runtime modules.
            if path.startswith(OMITTED_TESTS) or path.endswith('.dist-info/direct_url.json'):
                del entries[path]
            elif path == SSH_MODULE:
                entries[path] = adapt_ssh_marker(entries[path])
            elif is_native(path):
                if path.endswith('/libc++_shared.so'):
                    entries[path] = cxx_bytes
                    cxx.append(sha256(cxx_bytes))
                elf_metadata(entries[path])
        files[ASSETS + name] = zip_bytes(entries)
    if len(cxx) != 1:
        raise ValueError('Exactly one Python C++ runtime is required')
    helper_files = {p.relative_to(helpers).as_posix(): p.read_bytes() for p in sorted(helpers.rglob('*.py')) if '__pycache__' not in p.parts}
    if not {'app.py', 'base/spider.py', 'runtime/loader.py'}.issubset(helper_files):
        raise ValueError('Python helper sources are missing')
    files[ASSETS + 'app.imy'] = zip_bytes(helper_files)
    build['assets'] = {name[len(ASSETS):]: hashlib.sha1(data).hexdigest() for name, data in files.items()
                       if name.startswith(ASSETS) and name != ASSETS + 'build.json'}
    files[ASSETS + 'build.json'] = json.dumps(build, sort_keys=True, separators=(',', ':')).encode()
    metadata = {'schema': 1, 'upstream': UPSTREAM, 'python': report['inputs']['sources']['python']['version'],
                'chaquopy': '17.2.0', 'abi': ABI, 'native_archive_sha256': report['sha256'],
                'patchelf': '0.19.3', 'cxx_sha256': cxx[0], 'cxx_provenance': cxx_record,
                'source_adaptations': [SSH_ADAPTATION], 'omitted_test_trees': list(OMITTED_TESTS),
                'helpers': {name: sha256(data) for name, data in helper_files.items()},
                'payloads': {name: sha256(data) for name, data in files.items() if name.startswith(('jni/', ASSETS))}}
    files[METADATA] = json.dumps(metadata, sort_keys=True, separators=(',', ':')).encode()
    asset_build(files)
    output_archive.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(prefix=output_archive.name + '.', dir=output_archive.parent, delete=False) as staged:
        temporary = Path(staged.name)
        staged.write(zip_bytes(files))
    try:
        if read_zip(temporary) != files:
            raise ValueError('Prepared Python archive readback mismatch')
        temporary.replace(output_archive)
    finally:
        temporary.unlink(missing_ok=True)
    return metadata


def verify_payloads(files, record):
    """Check final APK bytes, including added/removed assets, after AGP packaging."""
    if (record['schema'], record['upstream'], record['python'], record['chaquopy'], record['abi']) != (
            1, UPSTREAM, '3.10.22', '17.2.0', ABI):
        raise ValueError('Unexpected packaged Python runtime identity')
    expected = {}
    for name, digest in record['payloads'].items():
        if name.startswith(f'jni/{ABI}/') and name.rsplit('/', 1)[-1] in LIBRARIES:
            target = 'lib/' + name[4:]
        elif name.startswith(ASSETS):
            target = name
        else:
            raise ValueError('Unexpected Python payload identity')
        expected[target] = digest
    actual = {name for name in files if name.startswith(ASSETS) or
              (name.startswith('lib/') and name.rsplit('/', 1)[-1] in LIBRARIES)}
    required = {f'lib/{ABI}/{name}' for name in LIBRARIES}
    if actual != set(expected) or not required.issubset(actual):
        raise ValueError('Packaged Python inventory mismatch')
    for name, digest in expected.items():
        if sha256(files[name]) != digest:
            raise ValueError('Packaged Python payload checksum mismatch: ' + name)
    build = asset_build(files)
    if set(build['assets']) != {name[len(ASSETS):] for name in actual
                               if name.startswith(ASSETS) and name != ASSETS + 'build.json'}:
        raise ValueError('Packaged Python asset manifest is incomplete')
    native = {}
    helpers = read_zip(files[ASSETS + 'app.imy'])
    if {name: sha256(data) for name, data in helpers.items()} != record['helpers']:
        raise ValueError('Packaged Python helpers differ from their manifest')
    cxx = []
    for name in sorted(actual):
        entries = read_zip(files[name]) if name.endswith('.imy') else {name: files[name]}
        for path, data in entries.items():
            if is_native(path):
                native[name + ':' + path] = elf_metadata(data)
                if path.endswith('/libc++_shared.so'):
                    cxx.append(sha256(data))
            if path.endswith('.dist-info/direct_url.json'):
                raise ValueError('Python package contains build-machine paths')
    if cxx != [record['cxx_sha256']] or record['cxx_provenance']['output_sha256'] != cxx[0]:
        raise ValueError('Packaged Python C++ provenance mismatch')
    return {'payloads': len(actual), 'native_libraries': len(native), 'helpers': len(helpers)}


def verify_requirements(files, record, lock, inputs):
    if record.get('source_adaptations') != [SSH_ADAPTATION] or record.get('omitted_test_trees') != list(OMITTED_TESTS):
        raise ValueError('Python source adaptation provenance mismatch')
    expected = {}
    distributions = set()
    for package in lock['packages']:
        data = (inputs / package['kind'] / package['file']).read_bytes()
        if sha256(data) != package['sha256']:
            raise ValueError('Python wheel checksum differs from the lock')
        for name, payload in read_zip(data).items():
            if '.dist-info/' in name:
                distributions.add(name.split('/', 1)[0])
            if (name.startswith(OMITTED_TESTS + ('chaquopy/include/', 'chaquopy/lib/cmake/', 'chaquopy/lib/pkgconfig/'))
                    or name.endswith('.la') or re.search(r'\.dist-info/(RECORD|WHEEL)$', name)):
                continue  # Build-only files intentionally omitted by Chaquopy/the preparer.
            if name in expected:
                raise ValueError('Python wheels contain overlapping runtime files')
            expected[name] = sha256(adapt_ssh_marker(payload) if name == SSH_MODULE else payload)
    if len(distributions) != len(lock['packages']):
        raise ValueError('Python wheel distribution inventory mismatch')
    expected['chaquopy/lib/libc++_shared.so'] = record['cxx_sha256']
    for name in distributions:
        expected[name + '/INSTALLER'] = sha256(b'pip\n')
        expected[name + '/REQUESTED'] = sha256(b'')
    actual = {}
    for name in ('requirements-common.imy', f'requirements-{ABI}.imy'):
        for path, data in read_zip(files[ASSETS + name]).items():
            if path in actual:
                raise ValueError('Duplicate packaged Python requirement file')
            actual[path] = sha256(data)
    if actual != expected:
        raise ValueError('Packaged Python requirements differ from the pinned wheels')
    return {'packages': len(distributions), 'files': len(actual)}
