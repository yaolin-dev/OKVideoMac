# OKVideoMac

English | [简体中文](README_zh-CN.md)

**A native macOS IPTV/VOD player for Apple Silicon with Xtream, M3U/XMLTV,
selected TVBox/CatVod/CatPaw-style providers, and libmpv playback.**

[![Latest release](https://img.shields.io/github/v/release/yaolin-dev/OKVideoMac?display_name=tag&sort=semver)](https://github.com/yaolin-dev/OKVideoMac/releases/latest)
[![CI](https://github.com/yaolin-dev/OKVideoMac/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/yaolin-dev/OKVideoMac/actions/workflows/ci.yml)
![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-000000?logo=apple&logoColor=white)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

## Download

### [Download the latest stable release →](https://github.com/yaolin-dev/OKVideoMac/releases/latest)

The latest stable release is **0.9.6 (Build 248)** for Apple Silicon Macs running macOS 12.0 or later.

Download the Developer ID signed and Apple-notarized [v0.9.6 DMG](https://github.com/yaolin-dev/OKVideoMac/releases/download/v0.9.6/OKVideoMac-0.9.6.dmg). Stapling, Gatekeeper, final DMG, installation and startup smoke checks passed.

> OKVideoMac is a player and provider client. It does not include third-party video sources, accounts, cookies, parsing services or DRM keys.

## Quick start

Open the DMG, drag `OKVideoMac.app` to Applications and launch it. You can leave Gatekeeper and SIP enabled.

**Play a channel in three steps.** Use an M3U playlist you have permission to use, with at least one working HTTP or HTTPS stream. No Android installation is needed.

1. Open **Live TV** and choose **Open Live TV Source Settings**. If you already have channels, open the live sources section in Settings.
2. Choose **Add… → Import Local Live TV File** and select your `.m3u` file. For a playlist link, choose **Add from URL or Pasted Content**, enter the URL and click **Add**.
3. Return to **Live TV**, select the new source and open a channel. If the list is empty, check that the file contains channel names and stream URLs.

![Import a fictional M3U playlist, select the Coast channel and play it](Docs/Media/quick-start.svg)

*Illustration with a fictional channel and an original landscape.*

**When is Android needed?** Some Java/Dex providers require the optional compatibility component. Before you confirm, check **Download Size** and **Required Disk Space** in the installation window. Review installed files under **Android Compatibility** in Settings. See [storage and removal](Docs/ANDROID_MANAGED_UNINSTALL.md).

The current release candidate is **0.9.7 (Build 249)**. [Search and Home changes](Docs/RELEASE_NOTES_0.9.7.md) · [Release checks](Docs/RELEASE_READINESS_0.9.7.md)

## New in 0.9.6

- Bound outstanding provider requests across successive searches and continuation pages.
- Restore local configuration and history before remote login, retain the selected source across asynchronous startup, and make history deletion and playback ownership consistent.
- Open the database off the main thread, defer inactive payloads, and index retained completion markers.
- Refine native settings navigation, filtering, scrolling, source inspection, backup and live guide controls.
- Track live-preview disk usage incrementally and separate startup, timeline and visible-frame diagnostics.
- Bundle 59,289 additional Han code points for offline subtitle fallback, preserving the original Noto font and existing subtitle modes.
- Add an illustrated three-step live-playback quick start and extend release regression checks.

[0.9.6 release notes](Docs/RELEASE_NOTES_0.9.6.md) · [Verification and checksums](Docs/RELEASE_VALIDATION_0.9.6.md)

## Why OKVideoMac

- **Native Mac experience.** A SwiftUI/AppKit interface designed for Apple
  Silicon, with native windows, sheets, keyboard behavior, accessibility, and
  macOS navigation—not a repackaged mobile interface.
- **libmpv playback.** VOD and live playback use libmpv/FFmpeg, with seeking,
  tracks, subtitles, playback speed, screenshots, fullscreen, and bounded
  fallback between available lines.
- **Flexible provider runtimes.** Native Xtream and CMS JSON plus selected TVBox/CatVod
  QuickJS, CatVod/CatPaw-style Node, and Java/Dex `csp_` Spider paths. The
  compatibility boundary is explicit rather than advertised as universal.
- **Search and library.** Isolated multi-provider search, details, favorites,
  history, progress restoration, and long-series episode navigation.
- **Live TV on macOS.** Import M3U, TXT, or JSON channel lists, use multiple
  lines, and load XMLTV EPG data without Android.
- **Managed Android Runtime.** When a supported Java/Dex Spider really needs
  Android, the app can install and manage its own pinned environment. Advanced
  users may explicitly choose a compatible External SDK instead.
- **Release engineering.** Public DMGs are Developer ID signed, notarized,
  stapled, checked by Gatekeeper, and accompanied by hashes and source/SBOM
  material.

## Compatibility at a glance

| Capability | Status | Notes |
| --- | --- | --- |
| Native macOS UI | Supported | SwiftUI/AppKit; no Android UI shell |
| Apple Silicon | Supported | `arm64`, macOS 12.0 or later |
| VOD and libmpv playback | Supported | Media behavior still depends on the source/server |
| Live TV and programme guide | Supported | M3U/TXT/JSON import, XMLTV and Native Xtream short EPG/Full Guide |
| Native Xtream | Supported | Authentication, Movies, Series, search, Basic Live and short EPG; server differences apply |
| Native CMS JSON | Supported | Home, category, filter, detail, search, and play handoff |
| QuickJS Spider | Selected | Compatible scripts matching the implemented API |
| Node Spider | Selected | CatVod/CatPaw-style video-interface subset |
| Java/Dex `csp_` Spider | Experimental | Requires Managed Runtime or a confirmed External SDK |
| Managed Android Runtime | Available | Recommended Android mode; installed only when needed |
| Managed component storage / uninstall | Available | Categorized usage; preserves user data and external SDKs |
| External Android SDK | Available | Explicit advanced-user choice; never auto-selected from `PATH` |
| Intel Mac | Not supported | No Intel or Universal Binary release is provided |

Compatibility depends on the source format, runtime, API shape, parsing
requirements, and media behavior—not only on an ecosystem name. See the
[full compatibility guide](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md).

## Android Runtime: optional and on demand

Most of OKVideoMac does **not** need Android. Native providers, QuickJS and
Node Spiders, live TV, XMLTV, search, and ordinary playback run directly on
macOS.

Only selected Java/Dex `csp_` Android Spider sources use the optional Android
Bridge:

- **Managed Runtime (recommended):** on the first real Dex request, OKVideoMac
  asks for confirmation, downloads the pinned JRE/Android components into its
  private Application Support directory, verifies them, and resumes the
  request. No Android Studio, Homebrew ADB, system Java, `ANDROID_HOME`, or
  manually created AVD is required.
- **External SDK (advanced):** users who already have a compatible Android SDK
  can select and confirm it in Settings. OKVideoMac does not silently switch
  modes because Android Studio, Homebrew, `PATH`, or environment variables
  expose another SDK.

Android Compatibility can show categorized storage usage and safely uninstall
Android components managed by OKVideoMac when they are no longer needed. Android
user data and login state, private ADB identity, user-data backups, runtime selection,
and external Android SDKs are preserved. The confirmation shows estimated reclaim
based on the recognized installation; it does not promise a fixed amount of space.
See [Android storage and uninstall](Docs/ANDROID_MANAGED_UNINSTALL.md).

Managed installation is transactional and separate from Emulator session
management. Full behavior, storage, repair, licensing, and current real-machine
validation limits are documented in [Android Bridge Setup](OKVideoMac/macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP.md).

## Provider and Spider support

| Source / runtime | Level | Current scope |
| --- | --- | --- |
| Native Xtream | Supported | Authentication, Movies, Series, search, live/EPG and declared programme archives; `direct_source` is unsupported |
| Native CMS JSON | Supported | Main provider path |
| CMS XML / native type 4 | Partial | Narrower coverage than CMS JSON |
| TVBox/CatVod-style QuickJS | Selected | `home`, `category`, `detail`, `search`, `play`, and selected helpers |
| CatVod/CatPaw-style Node `.js.md5` | Selected | Supported video-interface subset; not the complete CatPawOpen protocol |
| Java/Dex Android `csp_` | Experimental | Selected CatVod-style methods through the optional Bridge |
| M3U / TXT / JSON live lists | Supported | Dedicated live importer; top-level TVBox `lives` is not wired to it |
| XMLTV EPG | Supported | Remote HTTP(S), gzip, cache, and channel matching |
| Parser type 0 / 1 | Partial / Supported | WKWebView sniffing / JSON parsing |
| Parser types 2 / 3 / 4 | Unsupported | Fields may parse, but there is no complete execution path |

OKVideoMac implements selected TVBox-, CatVod-, and CatPaw-style interfaces;
it is not an official client for those projects and does not promise that every
public or private provider will work.

## Privacy and content sources

- No video catalogue, IPTV service, provider account, cookie, parser service,
  or DRM key is bundled.
- You choose the configurations, scripts, playlists, and media you are
  authorized to access. Remote Node bundles have broad execution capability;
  load only sources you trust.
- Logs and diagnostics are designed to redact credentials and private paths,
  but issue reports should still be reviewed before publication.
- OKVideoMac does not implement DRM bypass. Please use the project only with
  content and services you are permitted to access.

## System requirements

- macOS 12.0 Monterey or later;
- Apple Silicon (`arm64`); Intel Macs are not supported;
- network access for remote providers/media and, if selected, Managed Runtime
  installation;
- sufficient free disk space only when the optional Managed Android Runtime is
  installed.

## FAQ

### Is this TVBox for macOS?

OKVideoMac is an independent, native macOS TVBox-style provider client—not an
official TVBox app and not an Android wrapper. It implements selected compatible
configuration and Spider paths, so people looking for a TVBox for Mac should
check the compatibility table before assuming a particular source will work.

### Does OKVideoMac include video or live-TV sources?

No. It is a player/provider client. You supply configurations and playlists
that you are authorized to use; no third-party catalogue, account, cookie,
parsing service, or DRM key is bundled.

### Do I need Android Studio or an Android SDK?

Not for normal use, and not for Managed Runtime. If a selected Java/Dex
Android Spider needs Android, OKVideoMac can download and manage the required
environment after you confirm. External SDK remains an optional advanced mode.

### Why does a Java/Dex `csp_` Spider need Android?

That provider contains Android bytecode. OKVideoMac runs the supported subset
through a private Android Bridge; Native, QuickJS, Node, live-TV, and XMLTV
paths do not use it.

### Does it support CatVod macOS or CatPaw macOS providers?

It supports selected CatVod/FongMi-style QuickJS APIs and a selected
CatVod/CatPaw-style Node video subset. Java/Dex support is Experimental. It is
not complete TVBox, CatVod, CatPaw, or CatPawOpen ecosystem compatibility.

### Does it run on Intel Macs?

No. Current releases target Apple Silicon only; the app and optional Android
Runtime are not shipped as an Intel or Universal Binary stack.

## Known limitations

- Java/Dex compatibility remains Experimental. The Managed API 35 profile has
  real Emulator/Bridge/Dex E2E evidence on one M1 / macOS 14.8.8 host; Managed
  Emulator E2E on macOS 12, 13, and 15 remains unverified.
- QuickJS, Node, cloud, and web-sniffing paths cover selected interfaces and
  may need updates when upstream implementations change.
- TVBox/FongMi `lives` and supported catch-up rules are described in the [live catch-up scope](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md). Parser types 2/3/4 and DRM
  are not supported.
- Playback ultimately depends on libmpv, codecs, headers/cookies, the media
  server, and the selected provider.
- A large legacy database may cause a one-time startup pause.

## Development and architecture

Credential-free CI runs Core/Persistence tests in both Debug and Release, all Node tests,
offline audits and static checks, Android Release JVM tests, and an unsigned main App
Release compile. The `CI required` check succeeds only when every job succeeds.
See [CI coverage, local commands and limitations](Docs/CI.md). CI does not replace
playback/UI testing or the signed, notarized release process.

The repository separates core models/networking, SQLite persistence, macOS UI,
native playback bridges, provider runtimes, Managed Runtime installation, and
Android Emulator sessions. Installation and session lifecycle are deliberately
separate state machines.

- [Build from source](OKVideoMac/macOS/OKVideoMac/Docs/BUILDING.md)
- [Architecture](OKVideoMac/macOS/OKVideoMac/Docs/ARCHITECTURE.md)
- [Compatibility evidence](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)
- [Contributing](CONTRIBUTING.md)

Release builds require the repository's controlled scripts and fail-closed
checks; a local Debug compile is not a public release artifact.

## Release integrity

Compare the SHA-256 of your download with the [0.9.6 release verification record](Docs/RELEASE_VALIDATION_0.9.6.md). The signing and notarization results apply only to the published files listed there.

## Documentation

- [0.9.6 release notes](Docs/RELEASE_NOTES_0.9.6.md)
- [0.9.6 release verification and checksums](Docs/RELEASE_VALIDATION_0.9.6.md)
- [Release readiness](Docs/RELEASE_READINESS_0.9.6.md)
- [Corresponding-source release process](Docs/SOURCE_RELEASE_PROCESS.md)
- [CI and test coverage](Docs/CI.md)
- [Automatic updates](Docs/AUTOMATIC_UPDATES.md)

- [Detailed project documentation](OKVideoMac/README.md)
- [Compatibility guide](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)
- [Android Bridge Setup](OKVideoMac/macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP.md)
- [Build from source](OKVideoMac/macOS/OKVideoMac/Docs/BUILDING.md)
- [Architecture](OKVideoMac/macOS/OKVideoMac/Docs/ARCHITECTURE.md)
- [Android storage and uninstall](Docs/ANDROID_MANAGED_UNINSTALL.md)
- [Changelog](CHANGELOG.md)
- [Security policy](SECURITY.md)

## License

OKVideoMac is distributed under the [GNU General Public License v3.0](LICENSE).
Third-party components remain subject to their respective licenses and notices.
