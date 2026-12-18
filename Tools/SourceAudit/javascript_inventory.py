"""Verified bundled parser source, separate from the Mach-O inventory."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def javascript_inventory(app: Path) -> list[dict[str, str]]:
    source = REPO / "OKVideoMac/macOS/OKVideoMac/Resources/JavaScriptSyntax"
    pin = json.loads((source / "Acorn-UPSTREAM.json").read_text())
    lock = json.loads((REPO / "ThirdParty/source-release-lock.json").read_text())
    archives = [item for item in lock["inputs"] if item["id"] == pin["source_release_input"]]
    if len(archives) != 1 or archives[0]["sha256"] != pin["source_archive_sha256"]:
        raise SystemExit("Acorn corresponding source is not a pinned source-release input")
    for name, digest in ((pin["asset"], pin["sha256"]), ("Acorn-LICENSE.txt", pin["license_sha256"])):
        if hashlib.sha256((source / name).read_bytes()).hexdigest() != digest:
            raise SystemExit("Acorn retained source/license checksum mismatch")
    candidates = [app / "Contents/Resources" / pin["asset"],
                  app / "Contents/Resources/JavaScriptSyntax" / pin["asset"]]
    files = [path for path in candidates if path.is_file() and not path.is_symlink()]
    if len(files) != 1 or hashlib.sha256(files[0].read_bytes()).hexdigest() != pin["sha256"]:
        raise SystemExit("Bundled Acorn parser missing, duplicated or modified")
    notice = app / "Contents/Resources/Legal/THIRD_PARTY_LICENSES/Acorn-MIT.txt"
    if not notice.is_file() or hashlib.sha256(notice.read_bytes()).hexdigest() != pin["license_sha256"]:
        raise SystemExit("Bundled Acorn license missing or modified")
    return [{
        "name": "acorn", "version": pin["version"], "license": "MIT",
        "purl": f"pkg:npm/acorn@{pin['version']}", "path": files[0].relative_to(app).as_posix(),
        "sha256": pin["sha256"], "source_url": archives[0]["url"],
        "source_info": f"Unmodified {pin['source_path']}; archive SHA-256 {pin['source_archive_sha256']}",
        "artifact": "Bundled syntax parser; provider source is parsed as data, never evaluated",
    }]


def verify_javascript_documents(app: Path, spdx: dict, cdx: dict) -> set[str]:
    expected = javascript_inventory(app)[0]
    packages = [p for p in spdx["packages"] if p["name"] == expected["name"]]
    components = [c for c in cdx["components"] if c["name"] == expected["name"]]
    if len(packages) != 1 or len(components) != 1:
        raise SystemExit("Acorn SBOM component missing or duplicated")
    package, component = packages[0], components[0]
    refs = [r["referenceLocator"] for r in package.get("externalRefs", []) if r["referenceType"] == "purl"]
    if (package.get("packageFileName") != expected["path"] or package["versionInfo"] != expected["version"]
            or package["licenseDeclared"] != "MIT" or package["licenseConcluded"] != "MIT"
            or package.get("sourceInfo") != expected["source_info"] or refs != [expected["purl"]]
            or package["downloadLocation"] != expected["source_url"]
            or package.get("checksums") != [{"algorithm": "SHA256", "checksumValue": expected["sha256"]}]):
        raise SystemExit("Acorn SPDX metadata mismatch")
    props = {p["name"]: p["value"] for p in component.get("properties", [])}
    if (component["version"] != expected["version"] or component.get("purl") != expected["purl"]
            or component["licenses"] != [{"license": {"id": "MIT"}}]
            or component.get("hashes") != [{"alg": "SHA-256", "content": expected["sha256"]}]
            or props.get("okvideomac:bundle-path") != expected["path"]
            or props.get("okvideomac:source-info") != expected["source_info"]
            or props.get("okvideomac:source-url") != expected["source_url"]):
        raise SystemExit("Acorn CycloneDX metadata mismatch")
    return {expected["path"]}
