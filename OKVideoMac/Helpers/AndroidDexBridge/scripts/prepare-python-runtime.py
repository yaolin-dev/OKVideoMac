#!/usr/bin/env python3
"""Pinned FongMi Python inputs; adapted from TV 5bf18d6 (GPL-3.0-only)."""
import argparse
import hashlib
import json
import os
import re
import tempfile
import urllib.parse
import urllib.request
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ABIS = {"arm64-v8a", "armeabi-v7a"}
CACHE = None
OFFLINE = False
CACHE_PREFIX = "FongMi-Python-v1.1.0-"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "TV-Python-Runtime"})
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read(128 * 1024 * 1024 + 1)
    if len(data) > 128 * 1024 * 1024:
        raise ValueError("Python input exceeds 128 MiB")
    return data


def verified_bytes(path, url, expected, cache_name=None):
    cache_name = asset_name(cache_name) if cache_name else CACHE_PREFIX + asset_name(urllib.parse.unquote(urllib.parse.urlsplit(url).path.rsplit('/', 1)[-1]))
    cached = CACHE / cache_name if CACHE else None
    if path.is_file():
        data = path.read_bytes()
        if digest(data) == expected:
            if cached and (not cached.is_file() or digest(cached.read_bytes()) != expected):
                write_cache(cached, data)
            return data
    if cached and cached.is_file():
        data = cached.read_bytes()
        if digest(data) == expected:
            return data
    if OFFLINE:
        raise ValueError("Verified Python input is not cached: " + path.name)
    data = fetch(url)
    if digest(data) != expected:
        raise ValueError(f"SHA-256 mismatch: {url}")
    if cached:
        write_cache(cached, data)
    return data


def write_cache(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        with os.fdopen(handle, 'wb') as stream:
            stream.write(data)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def asset_name(name):
    if not isinstance(name, str) or not name or name in {".", ".."} or any(character in name for character in "/\\:"):
        raise ValueError(f"Invalid Python asset filename: {name}")
    return name


def read_manifest(data, lock, kind):
    manifest = json.loads(data)
    if kind == "pure-wheels":
        if len(manifest["wheels"]) != 1:
            raise ValueError("Incomplete pure Python wheels")
        return manifest
    producer = manifest["producer"]
    if any(producer[key] != lock[key] for key in ["repository", "commit", "tag"]):
        raise ValueError(f"Python producer mismatch: {kind}")
    if set(manifest["abis"]) != ABIS:
        raise ValueError(f"Incomplete Python ABIs: {kind}")
    return manifest


def manifest_entries(manifest, kind):
    if kind == "pure-wheels":
        yield from manifest["wheels"]
        return
    for abi, report in manifest["abis"].items():
        if report["abi"] != abi:
            raise ValueError(f"Python ABI mismatch: {kind}")
        if abi != "arm64-v8a":
            continue
        entries = report["wheels"] if kind == "wheels" else [report]
        if not entries:
            raise ValueError(f"Missing Python assets: {kind}/{abi}")
        yield from entries


def collect_assets(lock, directory, base):
    assets = {}
    manifests = {}
    for kind in ["wheels", "native-bundles", "pure-wheels"]:
        source = lock["manifests"][kind]
        name = asset_name(source["file"])
        data = verified_bytes(directory / kind / "manifest.json", base + name, source["sha256"])
        manifest = read_manifest(data, lock, kind)
        manifests[kind] = data
        for entry in manifest_entries(manifest, kind):
            name = asset_name(entry["file"])
            key = (kind, name)
            if key in assets:
                raise ValueError(f"Duplicate Python asset: {name}")
            assets[key] = entry["sha256"]
    return assets, manifests


def stage_assets(assets, directory, staging, base):
    for (kind, name), expected in assets.items():
        destination = directory / kind / name
        data = verified_bytes(destination, base + name, expected)
        if destination.is_file() and digest(destination.read_bytes()) == expected:
            continue
        staged = staging / kind / name
        staged.parent.mkdir(parents=True, exist_ok=True)
        staged.write_bytes(data)


def install_assets(kind, data, directory, staging):
    folder = directory / kind
    folder.mkdir(parents=True, exist_ok=True)
    staged = staging / kind
    if staged.is_dir():
        for source in staged.iterdir():
            os.replace(source, folder / source.name)
    metadata = staging / (kind + "-manifest.json")
    metadata.write_bytes(data)
    os.replace(metadata, folder / "manifest.json")


def sync(lock_file, directory, source=None):
    lock = json.loads(lock_file.read_text(encoding="utf-8"))
    repository = lock["repository"]
    if repository.count("/") != 1 or any(value in repository for value in ["..", "\\", ":", "?", "#"]):
        raise ValueError("Invalid Python producer repository")
    base = source.resolve().as_uri() + "/" if source is not None else f"https://github.com/{repository}/releases/download/{urllib.parse.quote(lock['tag'], safe='')}/"
    directory.mkdir(parents=True, exist_ok=True)
    assets, manifests = collect_assets(lock, directory, base)
    with tempfile.TemporaryDirectory(prefix="python-sync-", dir=directory) as temporary:
        staging = Path(temporary)
        if staging.resolve().parent != directory.resolve():
            raise ValueError("Invalid Python staging directory")
        stage_assets(assets, directory, staging, base)
        for kind, data in manifests.items():
            install_assets(kind, data, directory, staging)
    return {"repository": repository, "tag": lock["tag"], "commit": lock["commit"], "verifiedAssets": len(assets)}


def sync_requirements(runtime, directory):
    lock = json.loads((runtime / 'requirements.lock.json').read_text())
    if lock['schema'] != 1:
        raise ValueError('Unsupported Python requirements lock')
    packages = lock['packages']
    versions, hashed = [], []
    for item in packages:
        if (item['kind'] not in ('wheels', 'pure-wheels', 'dependencies')
                or re.fullmatch(r'[A-Za-z0-9_.-]+', item['name']) is None
                or re.fullmatch(r'[0-9A-Za-z_.+-]+', item['version']) is None
                or re.fullmatch(r'[0-9a-f]{64}', item['sha256']) is None
                or urllib.parse.urlsplit(item['url']).scheme != 'https'):
            raise ValueError('Invalid pinned Python requirement')
        versions.append(item['name'] + '==' + item['version'])
        hashed.append(versions[-1] + ' --hash=sha256:' + item['sha256'])
        asset_name(item['file']); asset_name(item['cache_file'])
    if len(set(line.split('==')[0].lower().replace('_', '-') for line in versions)) != len(versions):
        raise ValueError('Duplicate pinned Python requirement')
    if (runtime / 'requirements.txt').read_text().splitlines() != versions:
        raise ValueError('Python requirement versions differ from the lock')
    if (runtime / 'requirements.lock.txt').read_text().splitlines() != hashed:
        raise ValueError('Python pip hashes differ from the lock')
    with tempfile.TemporaryDirectory(prefix='requirements-sync-', dir=directory) as temporary:
        staged = []
        for item in packages:
            path = directory / item['kind'] / item['file']
            data = verified_bytes(path, item['url'], item['sha256'], item['cache_file'])
            if path.is_file() and digest(path.read_bytes()) == item['sha256']:
                continue
            pending = Path(temporary) / item['file']
            pending.write_bytes(data)
            staged.append((pending, path))
        for pending, path in staged:
            path.parent.mkdir(parents=True, exist_ok=True)
            os.replace(pending, path)
    return len(packages)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, help="Directory containing the CI release artifact")
    parser.add_argument("--cache", type=Path, default=Path(os.environ.get("OKVIDEOMAC_SOURCE_RELEASE_CACHE", ROOT / 'python-runtime/build/download-cache')))
    parser.add_argument("--offline", action="store_true", default=os.environ.get('OKVIDEOMAC_SOURCE_RELEASE_OFFLINE') == '1')
    args = parser.parse_args()
    CACHE = args.cache.resolve()
    OFFLINE = args.offline
    report = sync(ROOT / "python-runtime/native.lock.json", ROOT / "python-runtime/build/runtime-inputs", args.source)
    report['verifiedRequirements'] = sync_requirements(ROOT / 'python-runtime', ROOT / 'python-runtime/build/runtime-inputs')
    print(json.dumps(report, indent=2))
