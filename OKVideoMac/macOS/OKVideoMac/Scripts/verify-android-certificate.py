#!/usr/bin/env python3
"""Verify the APK signature and require every reported signer to match the pin."""

import argparse
from pathlib import Path
import re
import subprocess


def verify(apksigner: str, apk: str, expected: str) -> str:
    expected = expected.strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", expected):
        raise ValueError("Pinned Android certificate fingerprint is invalid")
    result = subprocess.run([apksigner, "verify", "--print-certs", apk],
                            check=True, capture_output=True, text=True)
    fingerprints = set()
    # Build Tools 35 prints "Signer #1 certificate ..."; 37 identifies the
    # scheme ("V2 Signer: certificate ..."). Neither prefix is the identity.
    marker = "certificate SHA-256 digest:"
    for line in result.stdout.splitlines():
        if marker not in line:
            continue
        fingerprint = line.split(marker, 1)[1].strip().lower()
        if not re.fullmatch(r"[0-9a-f]{64}", fingerprint):
            raise ValueError("apksigner returned a malformed certificate fingerprint")
        fingerprints.add(fingerprint)
    if fingerprints != {expected}:
        raise ValueError("Android Bridge signature does not match the pinned certificate")
    return expected


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apksigner", required=True)
    parser.add_argument("--apk", required=True)
    parser.add_argument("--pin", type=Path, required=True)
    args = parser.parse_args()
    try:
        print(verify(args.apksigner, args.apk, args.pin.read_text()))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from None
