# OKVideoMac Binary → Source Mapping

0.9.7（Build 249）已发布，标签 `v0.9.7` 固定构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。最终 DMG SHA-256 为 `46f546ebb68f6f3f7b8e41502c2f8d2930fb7671ba8b85fa45eaa20e42098a8f`。见[正式验证](RELEASE_VALIDATION_0.9.7.md)。

0.9.6（Build 248）已正式发布，标签 `v0.9.6` 固定构建提交 `bc8130951ea18c942f044b9862e09a580450c7c5`。最终 DMG SHA-256 为 `5b12820c70820896fd67714637be227da797b7e1dfe240e49a0cde6cce4581c4`。见[正式验证](RELEASE_VALIDATION_0.9.6.md)。

0.9.5（Build 247）已正式发布，标签 `v0.9.5` 固定构建提交 `72b6f25ae29540631beecd521bbe4c9849f6ea26`。最终 DMG SHA-256 为 `4c2c01d228355379ac9c036a98ad44df5b5c3e9218ca01e5381da4a29a4b8658`。见[正式验证](RELEASE_VALIDATION_0.9.5.md)。

0.9.4（Build 208）已正式发布，标签 `v0.9.4` 固定构建提交 `89455caa1e59fe8f798798b84374420fe0c65112`。最终 DMG SHA-256 为 `2d2ffd84375495c3ce9af815dae2f768b0ea50ece7247ea99b48af9cf4c80813`。见[正式验证](RELEASE_VALIDATION_0.9.4.md)。

0.9.4（Build 208）的源码索引、正式 DMG、APK 和 SBOM 由同一 release commit 生成，索引文件名为 `OKVideoMac-0.9.4-build208-SOURCE_RELEASE_INDEX.json`。见[发布说明](RELEASE_NOTES_0.9.4.md)。

**2026-11-05：0.9.2 / Build 198 已正式发布。** 签名、公证 Accepted、staple、Gatekeeper、安装、准确提交 CI 及 16 项匿名公开下载均通过。完整结果与 SHA-256 见[正式验证](RELEASE_VALIDATION_0.9.2.md)；下方历史记录保留各自范围。

上一正式版本为 0.9.3（Build 204），tag `v0.9.3` 固定 `5b3c2206fd77af20a1a207b0219846928a27e1a7`。`OKVideoMac-0.9.3-build204-SOURCE_RELEASE_INDEX.json` 和对应 manifest 绑定准确提交、APK、四份 SBOM 和最终 DMG。见[正式验证](RELEASE_VALIDATION_0.9.3.md)。

0.9.2（198）的 uchardet 静态输入与 Noto Sans CJK SC 字体分别由 native lock／构建配方和 SubtitleFonts/provenance.json 绑定，并随源码和许可证归档。`OKVideoMac-0.9.2-build198-SOURCE_RELEASE_INDEX.json` 与对应 manifest 绑定准确提交、APK、四份 SBOM 和最终 DMG；文件及 SHA-256 见正式验证。

## Published 0.9.1 (Build 182)

The historical 0.9.1 release is pinned by `v0.9.1` to
`e9acb58a0017dc9989de3bc4347d0c0ffd39be6c`. The public DMG,
`OKVideoMac-0.9.1.dmg`, is hash-bound to the corresponding project source,
third-party source, licenses, exact APK and SBOMs by
`OKVideoMac-0.9.1-build182-SOURCE_RELEASE_MANIFEST.json` and
`OKVideoMac-0.9.1-build182-SOURCE_RELEASE_INDEX.json`.
The internal ZIP remains the binary identity carrier, not a public user download.
All 16 public assets passed draft and anonymous download SHA-256 checks. See
[release validation](RELEASE_VALIDATION_0.9.1.md) for the exact hashes and
[source release process](SOURCE_RELEASE_PROCESS.md) for the complete asset set.

The generated release manifest and lock files are authoritative for current
component versions, hashes, patches and provenance. The 0.8.0 component table
below is historical evidence; it does not describe later additions such as DASH,
diagnostics SDKs or the current executable inventory. Previously recorded native
provenance limitations remain explicit; no full bit-for-bit reproduction is claimed.
Documentation-only commits do not change the release tag, binary or source archives.

## Historical 0.8.0 (Build 130) mapping

This document maps the notarized 0.8.0 (Build 130) release to source commit
`b049b381db52b5bbbeec9cf58bf54a5bd50a4f39`, pinned by `v0.8.0`. The generated
`OKVideoMac-0.8.0-build130-SOURCE_RELEASE_MANIFEST.json` records the exact
per-package commit and hashes. The DMG passed the
[distribution gates](RELEASE_VALIDATION_0.8.0.md). Later
documentation commits do not change the signed binary or archived source snapshot.
The v0.6.0/v0.6.1/v0.7.3 source sets remain historical evidence; native reproducibility
limitations below remain explicit.

The 0.8.0 release preserves the existing native/Maven dependency locks;
updated application and Bridge code is included at the exact release commit.
The formal source release archives the exact final release commit plus every
locked third-party source input.
Using a moving `main`, `master`, or `latest` URL is not acceptable.

| Distributed binary / content | Fixed corresponding source | Changes / build relationship | Release source status |
| --- | --- | --- | --- |
| `Contents/MacOS/OKVideoMac` | exact Git commit recorded in the adjacent `OKVideoMac-0.8.0-build130-SOURCE_RELEASE_MANIFEST.json` and fixed by `v0.8.0` | Xcode Release arm64 build | Deterministic project source is verified against the internal ZIP carrier; the public DMG is independently verified and hash-bound by the same outer manifest |
| OKVideoKit code linked into the executable | `macOS/OKVideoMac/Packages/OKVideoKit` at the same project commit | project source, `GPL-3.0-only` | Fixed source is included in the published project archive |
| `libOKMPVBridge.dylib` | `macOS/OKVideoMac/Native/MPVBridge/OKMPVBridge.c` and `.h` at the same release commit; the implementation was originally recovered from project-history commit `481dc64` | project bridge dynamically linked to patched mpv and FFmpeg; restored source exports the stable 25-symbol interface including both media-probe functions | Exact stable project source is present; rebuild and 25-symbol comparison pass; published source archive contains the bridge |
| `libmpv.dylib` | [mpv v0.41.0 archive](https://github.com/mpv-player/mpv/archive/refs/tags/v0.41.0.tar.gz), SHA `ee21092a5ee427353392360929dc64645c54479aefdb5babc5cfbb5fad626209`, plus `Patches/mpv-0.41.0-coreaudio-without-cocoa.patch`, SHA `f57fa49d8916d3ffc3834bb3f2a53b041c0113984bbd9f3ef6b68257b3c0af9f` | GPL-enabled Meson build; modified source | Source archive, patch, build script/options, license and hashes are included in the generated third-party source/license archives |
| FFmpeg six-dylib family | [FFmpeg 7.1.4 archive](https://ffmpeg.org/releases/ffmpeg-7.1.4.tar.xz), SHA `71f4aac3573ed9060489cb62526a6c7dda815ae10993789611acd7be9fa9fbf4` | Locked script replays the embedded LGPL configuration; isolated rebuild preserves arm64, min macOS 12, sonames, public symbols and capability smoke | `VERIFIED` exact source + functional recipe; `PARTIAL` original-batch/bit-for-bit provenance due SDK drift |
| `libass.9.dylib` | [libass 0.17.5 tag archive](https://github.com/libass/libass/archive/refs/tags/0.17.5.tar.gz), SHA `fa286fc9ee1ba3b932703a3df7b8474d01dc8abe29ec69b6fa68781dc4bf7acc` | retained source matches version; complete binary replay not proven | `PARTIAL` |
| `libharfbuzz.0.dylib` | [HarfBuzz 14.2.1 archive](https://github.com/harfbuzz/harfbuzz/releases/download/14.2.1/harfbuzz-14.2.1.tar.xz), SHA `a54a5d8e9380a41fbb762ce367bcbf7704792dfca0d93f1bbca86c5a57902e0e` | retained source matches version; complete binary replay not proven | `PARTIAL` |
| libplacebo, FreeType, FriBidi, Brotli, Little CMS, libpng, libjpeg-turbo, XZ/liblzma, SQLite, GNU libiconv, bzip2, zlib, libc++ and libc++abi dylibs | exact versions and Portfile source checksums in `SOURCE_PROVENANCE_MANIFEST.md`; retained MacPorts receipts/Portfiles | recursively copied dynamic inputs; full build batch/log not retained | `PARTIAL`; native lock/source bundle added, but zlib exact archive and historical libc++ input remain open |
| `libOKQuickJS.dylib` | project bridge at fixed commit plus [QuickJS 2025-09-13-2](https://bellard.org/quickjs/quickjs-2025-09-13-2.tar.xz), SHA `996c6b5018fc955ad4d06426d0e9cb713685a00c825aa5c0418bd53f7df8b0b4` | unmodified QuickJS archive is force-loaded statically into project bridge | Exact inputs mapped in the published project and third-party source archives |
| `Contents/Resources/NodeRuntime/node` | [official Node 22.23.0 darwin-arm64 archive](https://nodejs.org/download/release/v22.23.0/node-v22.23.0-darwin-arm64.tar.gz), SHA `e0f383a215dd3093de6d2c74f87056dc2306a2e09ad494cbffdba28f89046f56`; [source archive](https://nodejs.org/download/release/v22.23.0/node-v22.23.0.tar.gz), SHA `61fd42cd1c3ff04a849f5ad5d08c58b111831944b5b94bc90fc623eab41418a2` | copied official binary is re-signed with project entitlements; no source patch | `VERIFIED`; mirror/reference the fixed source archive in release materials |
| `AndroidDexBridge-release.apk` project code | `Helpers/AndroidDexBridge` at the manifest's exact project commit | Gradle 8.9 Release APK with tracked `app/gradle.lockfile` | Included in deterministic project source archive with wrapper, build instructions and exact dependency lock |
| APK FongMi/TV `catvod` | [FongMi/TV commit `5fdff00a…`, `catvod/src/main`](https://github.com/FongMi/TV/tree/5fdff00a602dc56e8ba756174daef20edab024f2/catvod/src/main), plus local `Helpers/AndroidDexBridge/catvod` | copied and modified; exact diff recorded in `FONGMI_CATVOD_CHANGES.md` | Source-only upstream subset plus local modified source and change notice are included in the 0.8.0 third-party source archive and hash-bound |
| APK Maven runtime artifacts | exact coordinates in `Helpers/AndroidDexBridge/THIRD_PARTY_NOTICES.md` and Gradle dependency caches | compiled/dexed into APK | `xpp3:1.1.3.3` is excluded after exact source recovery failed; the remaining source set is included in the generated third-party source archive |
| APK `juniversalchardet:1.0.3` covered code | Maven sources JAR SHA `3d1cb067f5cfe3cc19b77c837156f22368462af9acac5dd878e785966758fc27`; exact per-file audit in `Docs/compliance/juniversalchardet-1.0.3-file-license-audit.json` | all 62 unmodified JAR classes are in `classes2.dex`; GPL catvod/local bridge are in `classes.dex`; one APK/shared class-loader graph, no current static caller | Exact covered source remains included; removal is not proven safe for arbitrary dynamic Spiders; **DOCUMENTED LICENSE INTERPRETATION RISK**; independent legal review `NOT PERFORMED` |

## Release maintainer rule

`package-app.sh` creates the source-side index before signing and finalizes the
outer manifest/SHA256SUMS after both the verified internal ZIP carrier and the
final (possibly notarized and stapled) public DMG exist. The DMG, source
archives, notices, SBOMs, and checksums must be uploaded together. If a binary hash, version,
patch, build flag, or APK dependency changes, update the locks and mapping
before packaging. A generic upstream homepage is attribution, not a
corresponding-source answer.
