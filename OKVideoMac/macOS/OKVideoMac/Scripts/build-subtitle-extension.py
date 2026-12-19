#!/usr/bin/env python3
"""Rebuild the bundled, offline Han supplement from the pinned upstream TTF."""
import argparse
import hashlib
import io
import json
from pathlib import Path

import fontTools
from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[1] / "Resources/SubtitleFonts"
HAN = [(0x3400, 0x4DBF), (0x4E00, 0x9FFF), (0xF900, 0xFAFF),
       (0x20000, 0x2EE5F), (0x2F800, 0x2FA1F), (0x30000, 0x3347F)]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream", type=Path, help="PlangothicP1-Regular.ttf (see provenance.json)")
    args = parser.parse_args()
    lock = json.loads((ROOT / "provenance.json").read_text())
    primary = ROOT / lock["file"]
    extra = lock["extension"]
    if fontTools.version != extra["fontTools"]:
        parser.error("Use fonttools==" + extra["fontTools"])
    if digest(primary) != lock["sha256"] or digest(args.upstream) != extra["sourceSHA256"]:
        parser.error("Unexpected source font checksum")

    font = TTFont(args.upstream, recalcTimestamp=False)
    with TTFont(primary) as base:
        missing = font.getBestCmap().keys() - base.getBestCmap().keys()
    wanted = {cp for cp in missing if any(lo <= cp <= hi for lo, hi in HAN)}
    options = subset.Options()
    options.name_IDs = [0, 13, 14]  # Retain attribution and license, replace all product names.
    options.drop_tables += ["FFTM"]
    builder = subset.Subsetter(options=options)
    builder.populate(unicodes=wanted)
    builder.subset(font)
    names = font["name"]
    for key, value in {1: extra["family"], 2: "Regular", 3: "OKVideoHanExtension-Regular;1.0",
                       4: extra["family"] + " Regular", 5: "Version 1.0",
                       6: "OKVideoHanExtension-Regular"}.items():
        names.setName(value, key, 3, 1, 0x409)
    # libass searches the requested and default families before the OS provider.
    # A neutral legacy family alias makes this face reachable offline. Keep it
    # just below Regular so Noto wins initial selection regardless of file order.
    names.setName(lock["family"], 1, 3, 1, 0)
    font["OS/2"].usWeightClass = 395
    data = io.BytesIO()
    font.save(data)
    payload = data.getvalue()
    checksum = hashlib.sha256(payload).hexdigest()
    if len(wanted) != extra["codePoints"] or checksum != extra["sha256"]:
        raise ValueError("Supplement differs from provenance.json")
    with TTFont(data) as generated:
        cmap = generated.getBestCmap()
        if cmap.keys() != wanted or 0x20000 not in cmap:
            raise ValueError("Incorrect supplemental character map")
        if any(not generated["glyf"][glyph].numberOfContours for glyph in set(cmap.values())):
            raise ValueError("Empty glyph in supplemental character map")
    (ROOT / extra["file"]).write_bytes(payload)
    print(f"{len(wanted)} supplemental code points, SHA-256 {checksum}")


if __name__ == "__main__":
    main()
