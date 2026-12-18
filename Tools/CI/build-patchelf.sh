#!/usr/bin/env bash
# Build the exact host tool used by the Android Python library transform.
set -euo pipefail
dest="${1:?expected a new build directory}"
mkdir "$dest"
python3 - "$dest" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import sys
import urllib.request

inputs = json.loads(Path('ThirdParty/source-release-lock.json').read_bytes())['inputs']
entry, = [item for item in inputs if item['id'] == 'python-build-patchelf']
if entry['version'] != '0.19.3' or not entry['url'].startswith('https://'):
    raise RuntimeError('Unexpected PatchELF input')
cache = os.environ.get('OKVIDEOMAC_SOURCE_RELEASE_CACHE')
if cache and (Path(cache) / entry['filename']).is_file():
    data = (Path(cache) / entry['filename']).read_bytes()
elif os.environ.get('OKVIDEOMAC_SOURCE_RELEASE_OFFLINE') == '1':
    raise RuntimeError('Missing offline PatchELF input')
else:
    with urllib.request.urlopen(entry['url'], timeout=60) as response:
        data = response.read(4 * 1024 * 1024)
if hashlib.sha256(data).hexdigest() != entry['sha256']:
    raise RuntimeError('PatchELF archive SHA-256 mismatch')
(Path(sys.argv[1]) / 'input.tar.bz2').write_bytes(data)
PY
cd "$dest"
tar -xjf input.tar.bz2 --strip-components=1
./configure
make -j2
test "$(src/patchelf --version)" = 'patchelf 0.19.3'
