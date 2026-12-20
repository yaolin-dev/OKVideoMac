# OKVideoMac Third-Party Notices

This is the authoritative third-party index for OKVideoMac 0.9.7 (Build 249). It
covers executable material actually shipped in the macOS App and its embedded
Android APK. Third-party software remains under its original terms; the
project's `GPL-3.0-only` license does not relicense it.

Exact hashes, build inputs, and evidence grades are in
`Docs/SOURCE_PROVENANCE_MANIFEST.md`. The source-release answer for each binary
is in `Docs/BINARY_SOURCE_MAPPING.md`. License paths below are relative to
`THIRD_PARTY_LICENSES/`.

## Native and process components

| Component | Version | Upstream / copyright | License | Use and linkage | Modified? / source and binary mapping | License file |
| --- | --- | --- | --- | --- | --- | --- |
| mpv / libmpv | v0.41.0 | [mpv-player/mpv v0.41.0](https://github.com/mpv-player/mpv/tree/v0.41.0); mpv authors | `GPL-2.0-or-later` build | Dynamic `Frameworks/libmpv.dylib` through the project bridge | Yes. Official archive plus `macOS/OKVideoMac/Patches/mpv-0.41.0-coreaudio-without-cocoa.patch`; see adjacent change notice | `mpv-GPL-2.0-or-later.txt`, `mpv-Copyright.txt` |
| FFmpeg family | 7.1.4 | [FFmpeg 7.1.4](https://ffmpeg.org/releases/ffmpeg-7.1.4.tar.xz); FFmpeg developers | `LGPL-2.1-or-later` build | Six dynamic `libav*`, `libswresample`, and `libswscale` dylibs | DASH redirect-base, static alternate-representation and single-file seek patches; pinned source and build recipe in `ThirdParty/native-lock.json` | `FFmpeg-LGPL-2.1-or-later.txt`, `FFmpeg-LICENSE.md` |
| libxml2 | 2.15.4 | [GNOME libxml2](https://download.gnome.org/sources/libxml2/2.15/libxml2-2.15.4.tar.xz) | `MIT` | Dynamic `libxml2.16.dylib`, FFmpeg DASH manifest parsing | Unmodified; pinned source and recipe in `ThirdParty/native-lock.json` | `libxml2-MIT.txt` |
| libass | 0.17.5 | [libass 0.17.5](https://github.com/libass/libass/releases/tag/0.17.5); libass authors | `ISC` | Dynamic `libass.9.dylib` | No local patch found; retained source, build reconstruction partial | `libass-ISC.txt` |
| libplacebo | 7.360.1, MacPorts `+opengl` | [haasn/libplacebo v7.360.1](https://github.com/haasn/libplacebo/archive/refs/tags/v7.360.1.tar.gz); libplacebo authors | `LGPL-2.1-or-later` | Dynamic `libplacebo.360.dylib` | No project patch; MacPorts receipt/Portfile provenance is partial | `libplacebo-LGPL-2.1-or-later.txt` |
| FreeType | 2.14.3 | [FreeType 2.14.3](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz); FreeType Project | `FTL` selected | Dynamic `libfreetype.6.dylib` | No project patch; MacPorts provenance is partial | `FreeType-FTL.txt` |
| HarfBuzz | 14.2.1 | [HarfBuzz 14.2.1](https://github.com/harfbuzz/harfbuzz/releases/tag/14.2.1); HarfBuzz authors | `MIT` | Dynamic `libharfbuzz.0.dylib` | No local patch found; retained source, build reconstruction partial | `HarfBuzz-MIT.txt` |
| FriBidi | 1.0.16 | [FriBidi v1.0.16](https://github.com/fribidi/fribidi/tree/v1.0.16); FriBidi authors | `LGPL-2.1-or-later` | Dynamic `libfribidi.0.dylib` | No project patch; MacPorts provenance is partial | `FriBidi-LGPL-2.1-or-later.txt` |
| Brotli | 1.2.0 | [google/brotli v1.2.0](https://github.com/google/brotli/tree/v1.2.0); Brotli Authors | `MIT` | Dynamic decoder/common dylibs | No project patch; MacPorts provenance is partial | `Brotli-MIT.txt` |
| Little CMS 2 | 2.19.1 | [Little-CMS 2.19.1](https://github.com/mm2/Little-CMS/releases/tag/lcms2.19.1); Marti Maria | `MIT` | Dynamic `liblcms2.2.dylib` | No project patch; MacPorts provenance is partial | `Little-CMS-2-MIT.txt` |
| libpng | 1.6.58 | [libpng v1.6.58](https://github.com/pnggroup/libpng/tree/v1.6.58); PNG Reference Library authors | `Libpng` | Dynamic `libpng16.16.dylib` | No project patch; MacPorts provenance is partial | `libpng-License.txt` |
| libjpeg-turbo | 3.2.0 | [libjpeg-turbo 3.2.0](https://github.com/libjpeg-turbo/libjpeg-turbo/tree/3.2.0); libjpeg-turbo and IJG authors | `BSD-3-Clause`, IJG, and `Zlib` portions | Dynamic `libjpeg.8.dylib` | No project patch; MacPorts provenance is partial | `libjpeg-turbo-LICENSE.md`, `libjpeg-turbo-README.ijg` |
| XZ / liblzma | 5.8.3 | [XZ Utils v5.8.3](https://github.com/tukaani-project/xz/tree/v5.8.3); XZ Utils authors | `0BSD` for liblzma | Dynamic `liblzma.5.dylib` | No project patch; MacPorts provenance is partial | `XZ-libLZMA-0BSD.txt` |
| SQLite | 3.53.4 | [SQLite 3.53.4 source archive](https://www.sqlite.org/2026/sqlite-autoconf-3530400.tar.gz); SQLite authors | Public Domain | Dynamic bundled `libsqlite3.dylib` | No project patch; MacPorts provenance is partial | `SQLite-Public-Domain.txt` |
| GNU libiconv | 1.18 | [GNU libiconv 1.18](https://ftp.gnu.org/pub/gnu/libiconv/libiconv-1.18.tar.gz); FSF and contributors | `LGPL-2.1-or-later` | Dynamic `libiconv.2.dylib` | No project patch; MacPorts provenance is partial | `GNU-libiconv-LGPL-2.1-or-later.txt` |
| bzip2 | 1.0.8 | [sourceware bzip2 1.0.8](https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz); Julian Seward | bzip2 license | Dynamic `libbz2.1.0.dylib` | No project patch; MacPorts provenance is partial | `bzip2-License.txt` |
| zlib | 1.3.2 | [zlib 1.3.2](https://github.com/madler/zlib/tree/v1.3.2); Jean-loup Gailly and Mark Adler | `Zlib` | Dynamic `libz.1.dylib` | No project patch; receipt identifies the version, but exact source/build chain remains partial | `zlib-License.txt` |
| libc++ / libc++abi | MacPorts 11.1.0 | LLVM Project contributors | `Apache-2.0 WITH LLVM-exception` (with legacy code under the bundled notices) | Dynamic `libc++.1.0.dylib`, `libc++abi.1.dylib` | MacPorts receipt copies from its clang-11 input; that historical build input is incomplete, so provenance is partial | `LLVM-Apache-2.0-WITH-LLVM-exception.txt` |
| QuickJS | 2025-09-13-2 | [bellard.org QuickJS](https://bellard.org/quickjs/); Fabrice Bellard and Charlie Gordon | `MIT` | Static archive force-loaded into dynamic `libOKQuickJS.dylib` | Upstream unmodified; project bridge is separate GPL project code; provenance verified | `QuickJS-MIT.txt` |
| Acorn | 8.16.0 | Acorn contributors; retained in the pinned [Node.js 22.23.0 source archive](https://nodejs.org/download/release/v22.23.0/node-v22.23.0.tar.gz) | `MIT` | Bundled `okvideo-acorn.js`, executed only to parse provider source as data | Unmodified archive member; asset, license and corresponding-source input checksums verified during SBOM generation | `Acorn-MIT.txt` |
| Node.js | 22.23.0 | [official Node.js v22.23.0 distribution](https://nodejs.org/download/release/v22.23.0/); Node.js contributors and bundled authors | `MIT` plus licenses reproduced in the distribution LICENSE | Separate executable process at `Resources/NodeRuntime/node` | Input binary is byte-identical to the official arm64 distribution; package step re-signs it without source modification | `Node.js-LICENSE.txt` |
| PLCrashReporter | 1.12.2 | [microsoft/plcrashreporter](https://github.com/microsoft/plcrashreporter/tree/0254f941c646b1ed17b243654723d0f071e990d0); Microsoft, Plausible Labs and contributors | `MIT AND Apache-2.0` (protobuf-c/encoding portions) | Upstream static arm64 framework linked into the App executable | Upstream unchanged; exact source commit/archive recorded in `ThirdParty/crash-diagnostics-lock.json` | `PLCrashReporter-LICENSE.txt`, `Apache-2.0.txt` |
| Sentry Cocoa | 9.30.1 | [getsentry/sentry-cocoa](https://github.com/getsentry/sentry-cocoa/tree/4f135c52afeeb1d6937eb93824c7ec1cddcaa372); Sentry and contributors | `MIT` | Official static XCFramework linked into the App; SDK crash handler disabled; consent-based upload in a bounded subprocess | Upstream unchanged; official binary checksum and matching tagged source commit/archive locked | `Sentry-LICENSE.txt` |
| OKMPVBridge / OKQuickJS bridge | 0.7.0 project source | OKVideoMac contributors | `GPL-3.0-only` | Project-built dynamic bridges | Project code; maps to the captured local acceptance source | Project `LICENSE` |

The FFmpeg 7.1.4 binaries report an LGPL configuration with
`--enable-zlib --enable-bzlib --enable-iconv --enable-lzma --enable-libxml2 --enable-demuxer=dash` and without
`--enable-gpl`, `--enable-version3`, `--enable-nonfree`, x264, x265,
libfdk-aac, OpenSSL, or GnuTLS. FFmpeg's retained `LICENSE.md` includes its
copyright/source guidance. Per FFmpeg's attribution guidance, this product
uses code from FFmpeg and includes software based in part on the work of the
Independent JPEG Group through libjpeg-turbo.

This product uses the FreeType Project under the FreeType License (`FTL`).

## Embedded Android bridge

`Contents/Resources/AndroidDexBridge-release.apk` is a separate executable
payload. It contains copied and modified FongMi/TV `catvod` source and its full
Gradle `releaseRuntimeClasspath`. The exact artifact/version/license table is
maintained in `Helpers/AndroidDexBridge/THIRD_PARTY_NOTICES.md` and is copied
into the App's `Resources/Legal/AndroidDexBridge/` directory.

The legacy transitive dependency `xpp3:xpp3:1.1.3.3` is explicitly excluded
from the Phase 2 APK because its exact corresponding source could not be
recovered. It is not part of the distributed runtime inventory. See
`Docs/XPP3_1_1_3_3_REMEDIATION.md`.

## On-demand Managed Android Runtime

The Release App contains a catalog and installer, but does not bundle the
multi-gigabyte Runtime payload. Only after explicit user action, OKVideoMac may
download the fixed `r1-api35-arm64-20260907` profile into its private
Application Support directory:

| Component | Fixed version | Source | License / terms |
| --- | --- | --- | --- |
| Azul Zulu JRE | 17.0.19+10 (Zulu 17.66.19), macOS arm64 | `cdn.azul.com` | GPL-2.0 with Classpath Exception; [Azul OpenJDK terms](https://www.azul.com/products/core/openjdk-terms-of-use/) |
| Android Command-line Tools | 22.0, build 15859902, macOS arm64 | `dl.google.com` | [Android SDK License](https://developer.android.com/studio/terms) |
| Android Platform Tools / ADB | 37.0.0 | `dl.google.com` | Android SDK License |
| Android Emulator | 36.6.11, build 15507667, macOS arm64 | `dl.google.com` | Android SDK License |
| Android Platform | API 35 r02, extension 13 | `dl.google.com` | Android SDK License |
| Google APIs system image | API 35 r09, extension 13, arm64-v8a | `dl.google.com` | Android SDK License |

Exact URLs, SHA-256 values, sizes, package identities, and archive layouts are
in the bundled `RuntimeCandidateMatrix.json`. License acceptance is presented
before download and is not preselected. These payloads are not part of the App
bundle's binary SBOM; diagnostics identify the installed generation and
versions separately.

## Build tooling distributed in source form

The repository tracks the Gradle 9.6.0 wrapper JAR. The wrapper properties lock
the official Gradle 9.6.0 binary distribution SHA-256. Gradle is Apache-2.0 and
its distribution NOTICE is retained as `Gradle-NOTICE.txt`. Gradle itself is
build tooling and is not included in the Release App.

## Sparkle 2.10.0

Official distribution and source are pinned in ThirdParty/sparkle-lock.json.
Copyright notices and the MIT, BSD-2-Clause and Zlib component licenses are
reproduced in THIRD_PARTY_LICENSES/Sparkle-LICENSE.txt. The five embedded
framework/helper executables are included in the exact packaged inventory.

## Subtitle compatibility

- uchardet 0.0.8: https://www.freedesktop.org/wiki/Software/uchardet/. Statically linked into the public GPL player for text subtitle charset detection. Original MPL 1.1 / GPL 2.0-or-later / LGPL 2.1-or-later notices are retained; this combination uses the GPL alternative. The pinned source archive is included with the corresponding source release. See `THIRD_PARTY_LICENSES/uchardet-LICENSE.txt` and `ThirdParty/native-lock.json`.
- Noto Sans CJK SC Regular 2.004, unmodified: https://github.com/notofonts/noto-cjk/tree/Sans2.004. SIL Open Font License 1.1; see `THIRD_PARTY_LICENSES/NotoSansCJK-OFL.txt`. The exact font and checksum are in `Resources/SubtitleFonts`. No system font installation is performed.
- OKVideo Han Extension is an OFL-1.1 subset of [Plangothic P1 V2.9.5795](https://github.com/Fitzgerald-Porthmouth-Koenigsegg/Plangothic_Project/releases/tag/V2.9.5795). Copyright (c) 2024 by Fitzgerald P. Köeingsegg. See `THIRD_PARTY_LICENSES/Plangothic-OFL.txt`. The subset contains only additional Han characters. Its names and weight were adapted for private libass fallback. The original Noto font remains unchanged.
  To reproduce the supplement, use FontTools 4.60.1 and run `python3 Scripts/build-subtitle-extension.py /path/to/PlangothicP1-Regular.ttf` from the macOS app project. The input URL and both checksums are in `Resources/SubtitleFonts/provenance.json`.

## Bundled Python runtime (Bridge 0.3.56 / Build 157)

FongMi Python host adaptations remain GPL-3.0-only. Chaquopy 17.2.0 is MIT;
CPython 3.10.22 retains its PSF license and bundled notices. The 28 fixed Python
requirements and native OpenSSL, SQLite, bzip2, libffi, XZ and NDK C++ components
are individually recorded in `python-runtime/requirements.lock.json`,
`native.lock.json`, `cxx-inputs.lock.json` and `licenses.lock.json` under
`OKVideoMac/Helpers/AndroidDexBridge`. Complete wheel notices and native notices
are retained under `OKVideoMac/THIRD_PARTY_LICENSES/Python`, copied into the App,
and hash-checked against the inventory. Both SPDX and CycloneDX include the 36
Python-related components and bind the original inputs to verified APK payloads.
The source release retains original wheels/native bundles as build inputs, their
pinned corresponding sources, copied host sources and all adaptation recipes.
Excluded self-test trees and the equivalent public OpenSSH format marker adaptation
are documented in `FONGMI_CATVOD_CHANGES.md`; upstream originals remain in the
source inputs. Existing third-party license terms and notices are preserved.

## FongMi Node protocol adaptations (Build 158)

The Swift Node route, configuration mapping, sidecar checksum and RSA manifest
compatibility is aligned with FongMi/TV `5bf18d6ae8b0ccd9b753ef98f932838de2eb7254`
(`nodejs` module, GPL-3.0-only). The filtered corresponding-source archive retains
that module and the upstream license. RSA verification uses the system Security
framework; the existing Node binary is unchanged.

## AndroidX WebKit 1.18.0

The Android bridge uses AndroidX WebKit 1.18.0 for profile-scoped browser storage and complete cookie attributes. Copyright The Android Open Source Project; Apache-2.0. The pinned Google Maven source JAR and its SHA-256 are recorded in `ThirdParty/source-release-lock.json` and included in the corresponding-source archive. License text: `OKVideoMac/THIRD_PARTY_LICENSES/Apache-2.0.txt`. Runtime feature availability is checked before use; no global-cookie fallback is permitted.

## FongMi reference fixtures

The official FongMi 5.8.9 host and the adapter in `Helpers/FongMiCompanion` are retained only as separate developer reference fixtures. The production application uses the original Android engine and does not include the companion adapter or download or launch a second engine. Upstream: https://github.com/FongMi/TV ; reference release: https://github.com/FongMi/Release/releases/tag/5.8.9 ; license: GNU GPL v3. Copied CatVod runtime source is described in the AndroidDexBridge notices above.

NanoHTTPD 2.3.1 (`org.nanohttpd:nanohttpd`) supplies the original bridge's plugin response ABI. Copyright (C) 2012 - 2015 nanohttpd; BSD-3-Clause. Unmodified dependency; license retained in `THIRD_PARTY_LICENSES/NanoHTTPD-BSD-3-Clause.txt`; exact sources JAR is SHA-256 locked and included. No additional server is started.
