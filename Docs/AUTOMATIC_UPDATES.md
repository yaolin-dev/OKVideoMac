# Automatic updates

0.9.7（Build 249）已发布，标签 `v0.9.7` 固定构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。最终 DMG SHA-256 为 `46f546ebb68f6f3f7b8e41502c2f8d2930fb7671ba8b85fa45eaa20e42098a8f`。见[正式验证](RELEASE_VALIDATION_0.9.7.md)。

0.9.6（Build 248）已正式发布，标签 `v0.9.6` 固定构建提交 `bc8130951ea18c942f044b9862e09a580450c7c5`。最终 DMG SHA-256 为 `5b12820c70820896fd67714637be227da797b7e1dfe240e49a0cde6cce4581c4`。见[正式验证](RELEASE_VALIDATION_0.9.6.md)。

0.9.5（Build 247）已正式发布，标签 `v0.9.5` 固定构建提交 `72b6f25ae29540631beecd521bbe4c9849f6ea26`。最终 DMG SHA-256 为 `4c2c01d228355379ac9c036a98ad44df5b5c3e9218ca01e5381da4a29a4b8658`。见[正式验证](RELEASE_VALIDATION_0.9.5.md)。

0.9.4（Build 208）已正式发布，标签 `v0.9.4` 固定构建提交 `89455caa1e59fe8f798798b84374420fe0c65112`。最终 DMG SHA-256 为 `2d2ffd84375495c3ce9af815dae2f768b0ea50ece7247ea99b48af9cf4c80813`。见[正式验证](RELEASE_VALIDATION_0.9.4.md)。

0.9.3（Build 204）已正式发布，标签 `v0.9.3` 固定构建提交 `5b3c2206fd77af20a1a207b0219846928a27e1a7`。最终 DMG SHA-256 为 `3656ac54490df7cd6778022e3f7bd7b454b86b49fcbb4598abe5578588807181`。见[正式验证](RELEASE_VALIDATION_0.9.3.md)。

**2026-11-05：0.9.2 / Build 198 已正式发布。** 签名、公证 Accepted、staple、Gatekeeper、安装、准确提交 CI 及 16 项匿名公开下载均通过。完整结果与 SHA-256 见[正式验证](RELEASE_VALIDATION_0.9.2.md)；下方历史记录保留各自范围。

上一个正式版本为 0.9.2（Build 198），tag `v0.9.2` 固定 `2bee29fa0f33fb2bec2ccfc30c7c2191323140cc`。本轮撤回标签已按用户最终确认更新，16 项资产与公开下载全部一致；见[正式验证](RELEASE_VALIDATION_0.9.2.md)。

0.9.2（198）的稳定 feed 沿用既有 HTTPS feed、公钥、Keychain 签名账号及锁定 Sparkle 2.10.0 工具；最终 DMG 的 Accepted、staple、不可变 URL、长度、DMG EdDSA 与 XML 签名，以及 latest 匿名下载字节均通过。不把签名与下载验证宣称为新一轮完整 Sparkle 更新安装周期。

## Published 0.9.1

At 0.9.1 publication, the stable latest feed offered **0.9.1 (182)**. All 16 public assets, latest feed bytes and XML/DMG signatures passed verification. The existing HTTPS feed, public key and pinned Sparkle tools are unchanged. This does not claim a new complete update-installation cycle. See [verification](RELEASE_VALIDATION_0.9.1.md).

## Published 0.9.0

At 0.9.0 publication, the stable feed offered **0.9.0 (155)**, above all earlier public builds. The existing HTTPS feed, Sparkle public key and pinned 2.10.0 tools are unchanged. All 16 draft and anonymous public downloads match local SHA-256 and GitHub digests; latest feed bytes, XML signature and the final downloaded DMG EdDSA signature pass. The public DMG also passes staple, codesign, Gatekeeper and disk-image verification. This does not claim a new complete Sparkle update-installation cycle. See [formal verification](RELEASE_VALIDATION_0.9.0.md).

## Published 0.8.7

At 0.8.7 publication, the stable latest feed offered 0.8.7 (140), above Build 139, retaining the existing HTTPS feed, public key and pinned Sparkle. All 16 public assets, latest feed bytes, XML signature and final downloaded DMG EdDSA signature pass. This does not claim a new complete Sparkle update-installation cycle. See [formal verification](RELEASE_VALIDATION_0.8.7.md).

## Published 0.8.6

At 0.8.6 publication, the stable latest feed offered 0.8.6 (139), retaining the existing HTTPS feed and public key. Its XML/DMG signatures and all 16 anonymous asset hashes pass. This does not claim a new complete Sparkle update-installation cycle. See [verification](RELEASE_VALIDATION_0.8.6.md).

## Published 0.8.5 update

At 0.8.5 publication, the stable latest feed offered 0.8.5 (138), retaining the existing HTTPS feed and public key. All 16 anonymous downloads, latest feed bytes and XML/DMG signatures pass. The formal App is installed and startup observed; this does not claim a complete new update-installation cycle or 24-hour schedule. See [verification](RELEASE_VALIDATION_0.8.5.md).

## Published 0.8.4 update

At 0.8.4 publication, the stable latest feed offered 0.8.4 (137), using the existing HTTPS URL and public key. The final signed appcast/DMG match, and all 16 anonymous public downloads have matching SHA-256. Stable 0.8.1–0.8.3 feed/key/version compatibility is retained. This does not claim a new native old-App UI run, a complete 24-hour schedule or end-to-end update installation.

Local previews without feed/key correctly disable Check for Updates. The formal App embeds `StableUpdateConfiguration.plist` and passes `verify_update_bundle.py --require-stable`. See [formal verification](RELEASE_VALIDATION_0.8.4.md). The earlier published observations below remain historical.

Sparkle is pinned to the official 2.10.0 distribution and source commit in
`ThirdParty/sparkle-lock.json`. `Scripts/prepare-sparkle.py` checks the archive
SHA-256 before extracting it, verifies its five executable paths, thins those
executables to arm64, and records provenance. The application does not contain
Sparkle's command-line signing tools or an update private key.

## User behavior

The application starts the updater only after startup, while active, with no
player, full-screen or modal window. A wrapper delays Sparkle's native consent
request if playback begins before it is shown. The user's decision is stored by
Sparkle; automatic checks can be changed in General settings. Checks run daily.
System profiling and automatic downloading/installing are disabled, including
old preferences. Scheduled update windows are suppressed during playback; the
application menu and General settings expose an available-version reminder.
Manual checks use the standard Sparkle UI.

Update release notes are generated as self-contained HTML by
`Tools/SourceAudit/update_release_notes.py`. The publishing format supports
headings, paragraphs, lists, fenced/inline code, bold text and HTTPS links;
unsupported syntax and raw HTML are escaped rather than executed. The template
wraps paragraphs, long words, links and code to Sparkle's existing viewport and
provides a visible vertical scrollbar with reserved width. Only the notes scroll;
Sparkle still owns the window, version header, action buttons and download status.
No JavaScript, external fonts, images or stylesheets are needed. New embedded
notes work in the already-shipped Sparkle 2.10.0 clients without a client upgrade.
This is a publishing-template change: replacing a local App alone does not
reformat an already-published feed. Generate and sign a new feed through the
normal release process; do not edit previously signed assets in place.

Downloading and installing require user choices. Deferring a staged install is
mapped to Sparkle's cancellation choice; it does not leave an install-on-quit
task. While downloading/preparing an accepted update, ordinary quit focuses the
update UI so the user can cancel or install first. Once installation is chosen,
the existing asynchronous AppState shutdown runs. Update termination cannot use
the normal 10-second forced-success fallback: a waiting window is displayed and
installation waits for real cleanup. If cleanup never returns, the update waits.
The normal quit fallback is unchanged. A shared ownership gate prevents the
ordinary relaunch helper and Sparkle from controlling the same restart.

## Packaging

Run `Scripts/prepare-sparkle.py`, generate the Xcode project with XcodeGen, then
use the existing `Scripts/package-app.sh`. Packaging prepares the pinned runtime
again and supplies its exact path to Xcode. The Release path signs all nested
Sparkle executables, nested app/XPC bundles, and the framework inside out. SBOM,
checksum, source binding, architecture, minimum OS, signature and entitlement
checks still apply. The approved inventory is the exact set of 38 paths in `ThirdParty/approved-macho-paths.json`, including the two static diagnostics resource stubs and the current native DASH dependencies. It replaces the previous numeric 29-object assertion. Extra, missing or substituted paths fail.

Optional `OKVIDEOMAC_UPDATE_CONFIG` names a plist with `SUFeedURL`,
`SUPublicEDKey` (base64 32-byte Ed25519 public key), and `OKUpdateChannel`.
Distribution packaging defaults to the checked-in public configuration at
`Supporting/StableUpdateConfiguration.plist`. The stable HTTPS feed is
`https://github.com/yaolin-dev/OKVideoMac/releases/latest/download/appcast.xml`.
The distribution gate rejects local-test and unconfigured channels. The unsigned source template uses `unconfigured` and no URL/key;
it displays an unavailable state and makes no update request. Never commit a
private key. Archive and appcast signatures are generated after final packaging;
do not modify the DMG afterward. `SURequireSignedFeed`, pre-extraction validation
and an infinite signed-feed failure retention period are required by bundle gates.
Sparkle's upstream key-rotation behavior can accept a valid same-Team-ID Developer
ID archive when its EdDSA archive signature fails; signed appcast validation is
still required. Do not describe this as an unconditional two-signature AND check.

For explicitly local testing, `--mode local --local-acceptance --local-developer-id`
requires a captured source snapshot and `DEVELOPER_ID_APPLICATION`. It uses all
Developer ID signature/Library Validation gates, but the snapshot remains
`acceptanceOnly: true` and `publicReleaseEligible: false`. It cannot be notarized
through this option. Ordinary local ad-hoc and clean-commit distribution gates
are unchanged. Local updates use `local-test` and only `http://127.0.0.1:PORT`.
A build records its public configuration in the signed Info.plist. The local
server must be running for the test feed to work. This does not publish a release.

## Acceptance

Use AppUpdateTests plus existing playback, language-relaunch, history and Android
shutdown tests. SourceAudit tests reject policy drift and altered inventories.
Real Sparkle installation tests must verify old-process exit before new launch,
one launch only, preserved history, cancellation, tampered feed/archive rejection,
and delayed cleanup beyond 10 seconds. Stage-2 probe artifacts are test fixtures,
not installable user deliverables. Actual AirPods/Bluetooth and manual listening
remain separate hardware acceptance; simulation cannot mark them as passed.

## Stable feed publication

The first public updater build is 0.8.1 (134). Version 0.8.0 does not contain
Sparkle and must be upgraded manually. Local builds 131-133 used a loopback test
feed; install the formal build manually to move to the stable feed.

`package-app.sh --mode distribution --notarize` uses the pinned official Sparkle
tools only after Apple returns Accepted and the final DMG passes staple validation.
`create_update_feed.py` checks the archive checksum, matches the Keychain public
key to the signed App, generates an appcast with embedded release notes and no
deltas, and verifies the archive and feed signatures. Its enclosure uses the
immutable version-tagged DMG URL. The final DMG must not change after signing the feed.
The signed `appcast.xml` joins the source-release manifest/SHA256SUMS and is the
one additional public asset beyond the existing 15-file release layout.

Signing uses Keychain account `OKVideoMac-release` (override with
`OKVIDEOMAC_SPARKLE_KEY_ACCOUNT`); only the public key is checked into source.
Do not export a private key into the repository, build artifacts or logs. Keep
the signing account available for subsequent releases; replacing it requires
Sparkle's documented key-rotation process. Developer ID and notary credentials
remain the existing release identities.

## Published 0.8.2 update

The stable latest feed now offers 0.8.2 (135), with the same public key and HTTPS
feed used by the formal 0.8.1 (134) App. The final notarized/stapled DMG and signed
feed were verified after public download. The unmodified 0.8.1 App's native
Check for Updates UI detected 0.8.2; that verifies feed/version compatibility,
not a 24-hour scheduled-timer run or a complete updater installation. Automatic
checks still require consent and defer during playback. Users confirm download
and installation. See [release verification](RELEASE_VALIDATION_0.8.2.md).
