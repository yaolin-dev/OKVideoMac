#!/usr/bin/env python3
"""Check the packaged Android runtime, rather than a build-cache copy."""
import argparse
import hashlib
from pathlib import Path
import struct
import zipfile


def verify(apk: Path, runtime: Path) -> None:
    with zipfile.ZipFile(apk) as bundle:
        name = "lib/arm64-v8a/libquickjs-wrapper.so"
        library = bundle.read(name)
        if library[:6] != b"\x7fELF\x02\x01" or struct.unpack_from("<H", library, 18)[0] != 183:
            raise ValueError("QuickJS JNI must be an arm64 ELF library")
        offset = struct.unpack_from("<Q", library, 32)[0]
        size, count = struct.unpack_from("<HH", library, 54)
        loads = 0
        for index in range(count):
            entry = offset + index * size
            if struct.unpack_from("<I", library, entry)[0] != 1:
                continue
            loads += 1
            if struct.unpack_from("<Q", library, entry + 48)[0] < 16384:
                raise ValueError("QuickJS ELF load segment is not 16 KB aligned")
        if not loads:
            raise ValueError("QuickJS ELF has no load segments")
        section_offset = struct.unpack_from("<Q", library, 40)[0]
        section_size, section_count, string_index = struct.unpack_from("<HHH", library, 58)
        string_entry = section_offset + section_size * string_index
        string_offset, string_length = struct.unpack_from("<QQ", library, string_entry + 24)
        names = library[string_offset:string_offset + string_length]
        for index in range(section_count):
            name_offset = struct.unpack_from("<I", library, section_offset + section_size * index)[0]
            name = names[name_offset:].split(b"\0", 1)[0]
            if name.startswith((b".debug_", b".zdebug_")):
                raise ValueError("Release JNI contains unstripped debug information")
        for symbol in (b"Java_com_fongmi_quickjs_QuickJS_create", b"Java_com_fongmi_quickjs_QuickJS_evaluate"):
            if symbol not in library:
                raise ValueError("QuickJS JNI entry points are missing")
        verified = 0
        for directory, prefix in ((runtime / "src/main/assets", "assets/"),
                                  (runtime / "upstream/src/main/resources", "")):
            for source in directory.rglob("*"):
                if not source.is_file():
                    continue
                target = prefix + source.relative_to(directory).as_posix()
                # Android may merge license resources; execution resources must be exact.
                if target.startswith("META-INF/"):
                    continue
                if hashlib.sha256(bundle.read(target)).digest() != hashlib.sha256(source.read_bytes()).digest():
                    raise ValueError("Packaged runtime resource differs: " + target)
                verified += 1
        dex = b"".join(bundle.read(name) for name in bundle.namelist()
                       if name.startswith("classes") and name.endswith(".dex"))
        for descriptor in (b"Lcom/fongmi/quickjs/RuntimeEntry;", b"Lcom/fongmi/quickjs/QuickJS;",
                           b"Lcom/okvideomac/dexbridge/BridgeStructuredDialog;"):
            if descriptor not in dex:
                raise ValueError("Packaged runtime implementation is missing")
        if b"Lcom/okvideomac/dexbridge/BridgeDialogFixtureActivity;" in dex:
            raise ValueError("Debug dialog fixture must not ship in Release")
        print(f"Android QuickJS verified: stripped arm64 JNI, 16 KB alignment, {verified} exact runtime resources")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("apk", type=Path)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[4]
    verify(args.apk, repo / "OKVideoMac/Helpers/AndroidDexBridge/quickjs")
