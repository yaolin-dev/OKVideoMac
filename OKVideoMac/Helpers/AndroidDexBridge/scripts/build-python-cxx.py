#!/usr/bin/env python3
"""Relink pinned NDK C++ archives with matching 16 KB LOAD and RELRO pages."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import tempfile
from python_runtime_archive import elf_metadata


def build(ndk, output, lock_file):
    lock = json.loads(lock_file.read_text())
    properties = dict(line.split('=', 1) for line in (ndk / 'source.properties').read_text().splitlines() if '=' in line)
    properties = {key.strip(): value.strip() for key, value in properties.items()}
    if properties.get('Pkg.Revision') != lock['ndk']:
        raise ValueError('Pinned NDK version is required for Python C++')
    host = {'Darwin': 'darwin-x86_64', 'Linux': 'linux-x86_64'}.get(platform.system())
    if host is None:
        raise ValueError('This build recipe requires macOS or Linux')
    tools = ndk / 'toolchains/llvm/prebuilt' / host
    for relative, expected in lock['inputs'].items():
        if hashlib.sha256((tools / relative).read_bytes()).hexdigest() != expected:
            raise ValueError('NDK C++ input checksum mismatch: ' + relative)
    libraries = tools / 'sysroot/usr/lib/aarch64-linux-android'
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='link-', dir=output) as temporary:
        staged = Path(temporary) / 'libc++_shared.so'
        # Existing Chaquopy extensions use libc++'s exported emulated TLS ABI.
        # Keep the actual implementation from the locked NDK compiler runtime;
        # extracting this object avoids exporting all compiler helper symbols.
        emutls = Path(temporary) / 'emutls.c.o'
        builtins = tools / 'lib/clang/21/lib/linux/libclang_rt.builtins-aarch64-android.a'
        emutls.write_bytes(subprocess.check_output([str(tools / 'bin/llvm-ar'), 'p', str(builtins), 'emutls.c.o']))
        command = [str(tools / 'bin' / (lock['target'] + '-clang++')), '-shared', '-nostdlib++',
                   '-Wl,-soname,libc++_shared.so', '-Wl,--whole-archive',
                   str(libraries / 'libc++_static.a'), str(libraries / 'libc++abi.a'), '-Wl,--no-whole-archive', str(emutls),
                   '-Wl,-z,max-page-size=16384', '-Wl,-z,common-page-size=16384', '-Wl,--no-undefined',
                   '-Wl,--exclude-libs,libunwind.a', '-Wl,--exclude-libs,libclang_rt.builtins-aarch64-android.a',
                   '-Wl,--build-id=sha1', '-Wl,--gc-sections', '-Wl,-z,relro,-z,now', '-llog', '-ldl', '-lm',
                   '-o', str(staged)]
        subprocess.run(command, check=True)
        subprocess.run([str(tools / 'bin/llvm-strip'), '--strip-unneeded', str(staged)], check=True)
        data = staged.read_bytes()
        metadata = elf_metadata(data)
        if metadata['soname'] != 'libc++_shared.so':
            raise ValueError('Relinked C++ SONAME mismatch')
        exports = subprocess.check_output([str(tools / 'bin/llvm-nm'), '-D', '--defined-only', str(staged)], text=True)
        if '__emutls_get_address' not in {line.split()[-1] for line in exports.splitlines() if line.split()}:
            raise ValueError('Python C++ runtime is missing the emulated TLS ABI')
        staged.replace(output / staged.name)
        record = {**lock, 'output_sha256': hashlib.sha256(data).hexdigest(), 'needed': metadata['needed']}
        (output / 'provenance.json').write_text(json.dumps(record, sort_keys=True, indent=2) + '\n')
        return record


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    for name in ('ndk', 'output', 'lock'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    result = build(args.ndk, args.output, args.lock)
    print('Verified Python C++ runtime:', result['ndk'], result['output_sha256'])
