#!/usr/bin/env python3
"""Generate deterministic SPDX and CycloneDX SBOMs for the packaged app/APK."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import uuid
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote
from approved_inventory import require_approved
from crash_sdk_inventory import static_sdk_inventory
from javascript_inventory import javascript_inventory
from python_inventory import python_inventory


REPO = Path(__file__).resolve().parents[2]
SPDX_NS = uuid.UUID("2a2eb62c-ad1f-4e9b-99b9-6d3ee855ecf7")
CDX_NS = uuid.UUID("ce6fdc54-4547-4142-b70f-3ed50cbd18f8")

NATIVE = {
    "CrashReporter": ("1.12.2", "MIT AND Apache-2.0"),
    "Sentry": ("9.30.1", "MIT"),    **{name: ("2.10.0", "MIT AND BSD-2-Clause AND Zlib") for name in ("Sparkle", "Autoupdate", "Updater", "Downloader", "Installer")},
    "OKVideoMac": ("OKVideoMac", "GPL-3.0-only"),
    "OKVideoLivePreview": ("0.8.7", "GPL-3.0-only"),
    "OKVideoMacRelauncher": ("0.5.0", "GPL-3.0-only"),
    "node": ("22.23.0", "MIT"),
    "libOKMPVBridge.dylib": ("0.3.41", "GPL-3.0-only"),
    "libOKQuickJS.dylib": ("2025-09-13-2", "GPL-3.0-only AND MIT"),
    "libmpv.dylib": ("0.41.0", "GPL-2.0-or-later"),
    "libavcodec.61.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libavfilter.10.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libavformat.61.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libavutil.59.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libswresample.5.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libswscale.8.dylib": ("7.1.4", "LGPL-2.1-or-later"),
    "libxml2.16.dylib": ("2.15.4", "MIT"),
    "libass.9.dylib": ("0.17.5", "ISC"),
    "libplacebo.360.dylib": ("7.360.1", "LGPL-2.1-or-later"),
    "libfreetype.6.dylib": ("2.14.3", "FTL"),
    "libharfbuzz.0.dylib": ("14.2.1", "MIT"),
    "libfribidi.0.dylib": ("1.0.16", "LGPL-2.1-or-later"),
    "libbrotlidec.1.dylib": ("1.2.0", "MIT"),
    "libbrotlicommon.1.dylib": ("1.2.0", "MIT"),
    "liblcms2.2.dylib": ("2.19.1", "MIT"),
    "libpng16.16.dylib": ("1.6.58", "Libpng"),
    "libjpeg.8.dylib": ("3.2.0", "BSD-3-Clause AND Zlib AND LicenseRef-IJG"),
    "liblzma.5.dylib": ("5.8.3", "0BSD"),
    "libsqlite3.dylib": ("3.53.4", "LicenseRef-Public-Domain"),
    "libiconv.2.dylib": ("1.18", "LGPL-2.1-or-later"),
    "libbz2.1.0.dylib": ("1.0.8", "bzip2-1.0.6"),
    "libz.1.dylib": ("1.3.2", "Zlib"),
    "libc++.1.0.dylib": ("11.1.0", "Apache-2.0 WITH LLVM-exception"),
    "libc++abi.1.dylib": ("11.1.0", "Apache-2.0 WITH LLVM-exception"),
}

LICENSE_REFS = {
    "LicenseRef-Python-XZ": (
        "XZ 5.4.6 liblzma public-domain notice",
        REPO / "OKVideoMac/THIRD_PARTY_LICENSES/Python/XZ-5.4.6-COPYING.txt",
    ),
    "LicenseRef-IJG": (
        "Independent JPEG Group notice",
        REPO / "OKVideoMac/THIRD_PARTY_LICENSES/libjpeg-turbo-README.ijg",
    ),
    "LicenseRef-Public-Domain": (
        "SQLite public-domain dedication",
        REPO / "OKVideoMac/THIRD_PARTY_LICENSES/SQLite-Public-Domain.txt",
    ),
    "LicenseRef-Bouncy-Castle": (
        "Bouncy Castle license",
        REPO / "OKVideoMac/THIRD_PARTY_LICENSES/Bouncy-Castle-MIT.txt",
    ),
}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def safe_id(value: str) -> str:
    return re.sub(r"[^A-Za-z0-9.-]", "-", value)


def timestamp(repo: Path) -> str:
    if (repo / "LOCAL_ACCEPTANCE_SNAPSHOT.json").is_file():
        from local_acceptance import validate
        value = validate(repo)["created_at"]
    else:
        value = subprocess.check_output(
            ["git", "show", "-s", "--format=%cI", "HEAD"], cwd=repo, text=True
        ).strip()
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    return parsed.astimezone(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def is_macho(path: Path) -> bool:
    result = subprocess.run(["file", str(path)], check=True, capture_output=True, text=True)
    return "Mach-O" in result.stdout


def native_inventory(app: Path) -> list[dict[str, str]]:
    result: list[dict[str, str]] = []
    for path in sorted((app / "Contents").rglob("*")):
        if path.is_symlink() or not path.is_file() or not is_macho(path):
            continue
        relative = path.relative_to(app).as_posix()
        basename = path.name
        if basename not in NATIVE:
            raise SystemExit(f"No SBOM metadata for bundled Mach-O: {relative}")
        version, license_id = NATIVE[basename]
        result.append(
            {
                "artifact": "Xcode-generated resource-only static SDK framework stub" if basename in ("CrashReporter", "Sentry") else "",
                "name": basename,
                "version": version,
                "license": license_id,
                "path": relative,
                "sha256": "" if relative == "Contents/MacOS/OKVideoMac" else sha256(path),
            }
        )
    require_approved(row["path"] for row in result)
    return result


def maven_license(group: str, artifact: str) -> str:
    coordinate = f"{group}:{artifact}"
    if coordinate == "org.nanohttpd:nanohttpd":
        return "BSD-3-Clause"
    if group == "com.chaquo.python.runtime":
        return "MIT"
    if coordinate == "com.googlecode.juniversalchardet:juniversalchardet":
        return "MPL-1.1"
    if group in ("net.engio", "org.brotli", "org.jsoup") or coordinate == "org.slf4j:slf4j-api":
        return "MIT"
    if coordinate == "com.android.tools:desugar_jdk_libs_nio":
        return "GPL-2.0-only WITH Classpath-exception-2.0"
    if coordinate == "com.android.tools:desugar_jdk_libs_configuration_nio":
        return "BSD-3-Clause"
    if group == "org.bouncycastle":
        return "LicenseRef-Bouncy-Castle"
    return "Apache-2.0"


def artifact_file(cache: Path, group: str, artifact: str, version: str) -> Path | None:
    root = cache / group / artifact / version
    if not root.is_dir():
        return None
    files = [candidate for candidate in root.rglob("*") if candidate.is_file()]
    exact = []
    for suffix in (".aar", ".jar", ".pom", ".module"):
        exact.extend(path for path in files if path.name == f"{artifact}-{version}{suffix}")
    return sorted(exact)[0] if exact else None


def android_bridge_version(lock: Path) -> str:
    """Use the same literal versionName enforced by the APK/host contract."""
    gradle = lock.with_name("build.gradle")
    values = re.findall(r'^\s*versionName\s*=\s*"([0-9]+(?:\.[0-9]+){2})"\s*$',
                        gradle.read_text(encoding="utf-8"), re.MULTILINE)
    if len(values) != 1:
        raise SystemExit("Expected one literal Android Bridge versionName for SBOM")
    return values[0]


def android_inventory(lock: Path, cache: Path, apk: Path) -> list[dict[str, str]]:
    version = android_bridge_version(lock)
    result = [
        {
            "name": "AndroidDexBridge",
            "version": version,
            "license": "GPL-3.0-only",
            "purl": f"pkg:generic/OKVideoMac-AndroidDexBridge@{version}",
            "artifact": "AndroidDexBridge-release.apk",
            "sha256": sha256(apk),
        },
        {
            "name": "FongMi-TV-catvod",
            "version": "5fdff00a602dc56e8ba756174daef20edab024f2",
            "license": "GPL-3.0-only",
            "purl": "pkg:github/FongMi/TV@5fdff00a602dc56e8ba756174daef20edab024f2",
            "artifact": "source compiled into classes.dex",
            "sha256": "",
        },
        {
            "name": "FongMi-TV-catvod-host-extensions",
            "version": "5bf18d6ae8b0ccd9b753ef98f932838de2eb7254",
            "license": "GPL-3.0-only",
            "purl": "pkg:github/FongMi/TV@5bf18d6ae8b0ccd9b753ef98f932838de2eb7254",
            "artifact": "Net/Local/Task/Dialog/Runtime source compiled into classes.dex",
            "sha256": "",
        },
    ]
    runtime_lock = lock.parent.parent / "quickjs/upstream-lock.json"
    if runtime_lock.is_file():
        for source in json.loads(runtime_lock.read_text())["inputs"]:
            result.append({
                "name": source["repository"],
                "version": source["commit"],
                "license": "Apache-2.0" if source["repository"].endswith("chicory") else "MIT",
                "purl": f"pkg:github/{source['repository']}@{source['commit']}",
                "source_url": f"https://github.com/{source['repository']}/tree/{source['commit']}",
                "artifact": "vendored source compiled into Android DEX/JNI",
                "sha256": "",
            })
        web_lock = runtime_lock.parent / "upstream/web/package-lock.json"
        for path, source in json.loads(web_lock.read_text())["packages"].items():
            if not path or source.get("dev"):
                continue
            name = path.rsplit("node_modules/", 1)[-1]
            license_id = "Apache-2.0 AND MIT" if name == "@web3-storage/multipart-parser" else source["license"]
            result.append({
                "name": name,
                "version": source["version"],
                "license": license_id,
                "purl": f"pkg:npm/{quote(name, safe='/')}@{source['version']}",
                "source_url": source["resolved"],
                "artifact": "upstream bundled Web API JavaScript; package-lock integrity retained",
                "sha256": "",
            })
    result.extend(python_inventory(apk))
    for raw in lock.read_text(encoding="utf-8").splitlines():
        # Gradle records every dependency-free configuration on the single
        # metadata line `empty=<configuration,...>`.  The configuration list
        # changes as Android Gradle Plugin tasks are exercised, but it never
        # represents a Maven component and therefore must not enter the SBOM.
        if not raw or raw.startswith("#") or raw.startswith("empty="):
            continue
        coordinate, configurations = raw.split("=", 1)
        # The same lock also contains instrumentation/JVM tests and AGP tooling.
        # Only libraries used to produce the shipped Release APK belong here.
        if not {"releaseRuntimeClasspath", "coreLibraryDesugaring"}.intersection(configurations.split(",")):
            continue
        pieces = coordinate.split(":")
        if len(pieces) != 3:
            raise SystemExit(f"Unexpected Gradle lock entry: {raw}")
        group, artifact, version = pieces
        source = artifact_file(cache, group, artifact, version)
        result.append(
            {
                "name": f"{group}:{artifact}",
                "version": version,
                "license": maven_license(group, artifact),
                "purl": f"pkg:maven/{quote(group, safe='')}/{quote(artifact, safe='')}@{quote(version, safe='')}",
                "artifact": source.name if source else "",
                "sha256": sha256(source) if source else "",
            }
        )
    return result


def spdx(name: str, version: str, items: list[dict[str, str]], created: str, seed: str) -> dict:
    document_id = str(uuid.uuid5(SPDX_NS, seed))
    packages = []
    relationships = []
    for index, item in enumerate(items, 1):
        package_id = f"SPDXRef-Package-{index}-{safe_id(item['name'])}"
        package = {
            "SPDXID": package_id,
            "name": item["name"],
            "versionInfo": item["version"],
            "downloadLocation": item.get("source_url", "NOASSERTION"),
            "filesAnalyzed": False,
            "licenseConcluded": item["license"],
            "licenseDeclared": item["license"],
            "copyrightText": "NOASSERTION",
        }
        if item.get("path"):
            package["packageFileName"] = item["path"]
        if item.get("sha256"):
            package["checksums"] = [{"algorithm": "SHA256", "checksumValue": item["sha256"]}]
        if item.get("purl"):
            package["externalRefs"] = [{
                "referenceCategory": "PACKAGE-MANAGER",
                "referenceType": "purl",
                "referenceLocator": item["purl"],
            }]
        if item.get("source_info"):
            package["sourceInfo"] = item["source_info"]
        if item.get("artifact"):
            package["comment"] = f"Resolved artifact: {item['artifact']}"
        packages.append(package)
        relationships.append({
            "spdxElementId": "SPDXRef-DOCUMENT",
            "relationshipType": "DESCRIBES",
            "relatedSpdxElement": package_id,
        })
    document = {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": name,
        "documentNamespace": f"https://okvideomac.invalid/spdx/{document_id}",
        "creationInfo": {"created": created, "creators": ["Tool: OKVideoMac-generate-sbom"]},
        "documentDescribes": [package["SPDXID"] for package in packages],
        "packages": packages,
        "relationships": relationships,
    }
    used_refs = sorted(
        reference
        for reference in LICENSE_REFS
        if any(reference in item["license"] for item in items)
    )
    if used_refs:
        document["hasExtractedLicensingInfos"] = [
            {
                "licenseId": reference,
                "name": LICENSE_REFS[reference][0],
                "extractedText": LICENSE_REFS[reference][1].read_text(encoding="utf-8"),
            }
            for reference in used_refs
        ]
    return document


def cyclonedx(name: str, version: str, items: list[dict[str, str]], created: str, seed: str) -> dict:
    components = []
    for index, item in enumerate(items, 1):
        license_value = item["license"]
        if " AND " in license_value or " OR " in license_value or " WITH " in license_value:
            licenses = [{"expression": license_value}]
        elif license_value.startswith("LicenseRef-"):
            licenses = [{"license": {"name": license_value}}]
        else:
            licenses = [{"license": {"id": license_value}}]
        component = {
            "type": "library" if index > 1 else "application",
            "bom-ref": item.get("purl") or f"urn:okvideomac:{safe_id(item['name'])}:{index}",
            "name": item["name"],
            "version": item["version"],
            "licenses": licenses,
            "properties": [],
        }
        if item.get("purl"):
            component["purl"] = item["purl"]
        if item.get("path"):
            component["properties"].append({"name": "okvideomac:bundle-path", "value": item["path"]})
        if item.get("artifact"):
            component["properties"].append({"name": "okvideomac:artifact", "value": item["artifact"]})
        if item.get("sha256"):
            component["hashes"] = [{"alg": "SHA-256", "content": item["sha256"]}]
        for key in ("source_info", "source_url"):
            if item.get(key):
                component["properties"].append({"name": "okvideomac:" + key.replace("_", "-"), "value": item[key]})
        components.append(component)
    serial = uuid.uuid5(CDX_NS, seed)
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "serialNumber": f"urn:uuid:{serial}",
        "version": 1,
        "metadata": {
            "timestamp": created,
            "tools": {"components": [{"type": "application", "name": "OKVideoMac-generate-sbom", "version": "1"}]},
            "component": {"type": "application", "name": name, "version": version},
        },
        "components": components,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--gradle-lock", required=True)
    parser.add_argument("--gradle-cache", default=str(Path.home() / ".gradle/caches/modules-2/files-2.1"))
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    app = Path(args.app).resolve()
    output = Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    version = str(info["CFBundleShortVersionString"])
    build = str(info["CFBundleVersion"])
    created = timestamp(REPO)
    native = native_inventory(app) + static_sdk_inventory(app) + javascript_inventory(app)
    android = android_inventory(
        Path(args.gradle_lock).resolve(),
        Path(args.gradle_cache).expanduser().resolve(),
        app / "Contents/Resources/AndroidDexBridge-release.apk",
    )
    android_version = android[0]["version"]
    seed = f"OKVideoMac-{version}-{build}-" + hashlib.sha256(
        json.dumps([native, android], sort_keys=True).encode()
    ).hexdigest()
    documents = {
        "OKVideoMac-macOS.spdx.json": spdx("OKVideoMac macOS", version, native, created, seed + "-mac-spdx"),
        "OKVideoMac-macOS.cdx.json": cyclonedx("OKVideoMac macOS", version, native, created, seed + "-mac-cdx"),
        "OKVideoMac-Android.spdx.json": spdx("OKVideoMac AndroidDexBridge", android_version, android, created, seed + "-android-spdx"),
        "OKVideoMac-Android.cdx.json": cyclonedx("OKVideoMac AndroidDexBridge", android_version, android, created, seed + "-android-cdx"),
    }
    for filename, document in documents.items():
        write_json(output / filename, document)
    print(f"Generated macOS SBOM: {len(native)} components")
    print(f"Generated Android SBOM: {len(android)} components ({sum(':' in item['name'] for item in android)} locked Maven modules)")


if __name__ == "__main__":
    main()
