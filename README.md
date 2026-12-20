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

The latest stable release is **0.9.7 (Build 249)** for Apple Silicon Macs running macOS 12.0 or later.

Download the Developer ID signed and Apple-notarized [v0.9.7 DMG](https://github.com/yaolin-dev/OKVideoMac/releases/download/v0.9.7/OKVideoMac-0.9.7.dmg). Stapling, Gatekeeper, final DMG, installation and startup smoke checks passed.

> OKVideoMac is a player and provider client. It does not include third-party video sources, accounts, cookies, parsing services or DRM keys.

## Quick start

Open the DMG, drag `OKVideoMac.app` to Applications and launch it. You can leave Gatekeeper and SIP enabled.

**Play a channel in three steps.** Use an M3U playlist you have permission to use, with at least one working HTTP or HTTPS stream. No Android installation is needed.

1. Open **Live TV** and choose **Open Live TV Source Settings**. If you already have channels, open the live sources section in Settings.
2. Choose **Add… → Import Local Live TV File** and select your `.m3u` file. For a playlist link, choose **Add from URL or Pasted Content**, enter the URL and click **Add**.
3. Return to **Live TV**, select the new source and open a channel. If the list is empty, check that the file contains channel names and stream URLs.

![Import a fictional M3U playlist, select the Coast channel and play it](Docs/Media/quick-start.svg)

*Illustration with a fictional channel and an original landscape.*

**Importing TVBox/FongMi live TV?** For multiple `lives` entries or a dynamic provider, open the associated VOD configuration and select or sync the live source there. The standalone importer accepts a single static entry.

**When is Android needed?** Java/Dex, modern FongMi JavaScript, Python and JAR parsers use the optional Android Bridge. Before you confirm, check **Download Size** and **Required Disk Space** in the installation window. Review installed files under **Android Compatibility** in Settings. See [storage and removal](Docs/ANDROID_MANAGED_UNINSTALL.md).

## New in 0.9.7

- Keep visible posters in place while search results arrive. Apply the selected ranking at completion if the reader is still at the top.
- Resolve a click against the film under the pointer at mouse-down, even if ranking changes before release. Cancel the click if the film disappears or the pointer leaves the card.
- Keep loaded artwork on repeated updates and while a different resolution of the same image loads.
- Restore Home once at startup. Keep a valid category selection during background refresh and preserve filters, loaded pages and scroll position for the same query.
- Ignore whitespace and object key order in ordinary remote JSON refreshes. Changes to endpoints, parameters and site ordering still take effect.

[0.9.7 release notes](Docs/RELEASE_NOTES_0.9.7.md) · [Verification and checksums](Docs/RELEASE_VALIDATION_0.9.7.md)

## Why OKVideoMac

- **Native Mac experience.** A SwiftUI/AppKit interface designed for Apple
  Silicon, with native windows, sheets, keyboard behavior, accessibility, and
  macOS navigation—not a repackaged mobile interface.
- **libmpv playback.** VOD and live playback use libmpv/FFmpeg, with seeking,
  tracks, subtitles, playback speed, screenshots, fullscreen, and bounded
  fallback between available lines.
- **Flexible provider runtimes.** Native Xtream and CMS JSON work alongside selected QuickJS, Node, Python and Java/Dex Spiders.
- **Search and library.** Isolated multi-provider search, details, favorites,
  history, progress restoration, and long-series episode navigation.
- **Live TV on macOS.** Import M3U, TXT and JSON playlists or sync compatible TVBox/FongMi live providers. Browse XMLTV and date-based guides, replay archived programmes or seek within a provider’s timeshift window when available.
- **On-demand Android Runtime.** Install the managed components when a provider or parser needs them, or choose a compatible external SDK.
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
| TVBox/FongMi live TV | Selected | Inline groups, static lists and compatible dynamic providers |
| Catch-up and timeshift | Selected | Programme archives and provider-defined playback windows |
| Native Xtream | Supported | Authentication, Movies, Series, search, live TV, short EPG, bounded Full Guide and eligible archives |
| Native CMS JSON | Supported | Home, category, filter, detail, search, and play handoff |
| Legacy native QuickJS | Selected | Scripts using the implemented APIs |
| Modern FongMi JavaScript | Selected | Requires the Android Bridge |
| Python Spider | Selected | Android Bridge with pinned dependencies |
| Node Spider | Selected | CatVod/CatPaw-style video-interface subset |
| Java/Dex `csp_` Spider | Experimental | Requires Managed Runtime or a confirmed External SDK |
| Managed Android Runtime | Available | Recommended Android mode; installed only when needed |
| Managed component storage / uninstall | Available | Categorized usage; preserves user data and external SDKs |
| External Android SDK | Available | Explicit advanced-user choice; never auto-selected from `PATH` |
| Intel Mac | Not supported | No Intel or Universal Binary release is provided |

Check the [compatibility guide](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md) and [catch-up guide](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md) for source formats, runtime requirements and playback limits.

## Android Runtime: optional and on demand

Native Xtream, CMS, legacy native QuickJS, Node, static playlists, XMLTV and ordinary playback run on macOS without Android.

Java/Dex `csp_` Spiders, modern FongMi JavaScript, Python Spiders and JAR parsers (types 2 and 3) use the optional Android Bridge. Dynamic live TV uses the runtime of its provider. A native provider may also select a parser that needs Android.

- **Managed Runtime (recommended):** when a request first requires Android, OKVideoMac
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
| Legacy native QuickJS | Selected | Supported script APIs and helpers on macOS |
| Modern FongMi JavaScript | Selected | `catvod` modules and class-based Spiders via the Android Bridge |
| Python Spider | Selected | Synchronous APIs and pinned dependencies via the Android Bridge |
| Node `.js.md5` / `node:` | Selected | CatVod/CatPaw/FongMi video APIs, with limited CatPawOpen compatibility |
| Java/Dex `csp_` | Experimental | Supported Spider methods via the Android Bridge |
| M3U / TXT | Supported | Channel groups and multiple streams |
| JSON live playlists | Selected | Group arrays, Live objects with `groups` and single-entry `lives` wrappers |
| TVBox/FongMi `lives` | Selected | Inline groups or one HTTP(S) reference. Import multiple entries through the VOD configuration |
| Dynamic live TV | Selected | `liveContent` for compatible Java, legacy and modern JS, Python and Node providers |
| XMLTV EPG | Supported | HTTP(S), gzip, caching and channel matching |
| TVBox/FongMi date-based EPG | Selected | Channel and date queries with time-zone handling |
| Programme catch-up | Selected | Declared M3U and TVBox/FongMi rules. Native Xtream archives require an eligible past programme and a valid server time zone |
| Provider timeshift | Selected | Supported `timeshift` endpoints with a dynamic timeline |
| Parser type 0 | Partial | WKWebView media sniffing |
| Parser type 1 | Supported | JSON parsing |
| Parser types 2 / 3 | Experimental | Android JAR `Json` / `Mix` parsers require matching classes |
| Parser type 4 | Selected | Runs up to three eligible type 0/1 parsers at once, returning the first success |

Parser type 4 is separate from native site type 4. OKVideoMac implements selected TVBox, FongMi, CatVod and CatPaw interfaces. It is an independent client and compatibility varies by provider.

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

No. The [optional runtime](#android-runtime-optional-and-on-demand) can install the required components after you confirm. Advanced users can select an external SDK.

### Why does a Java/Dex `csp_` Spider need Android?

It runs Android bytecode. Modern FongMi JavaScript, Python and JAR parsers also use the Bridge. Static playlists work without it. For dynamic live TV, check the provider’s runtime.

### Does it support CatVod macOS or CatPaw macOS providers?

Support varies by API and runtime. Check the [provider table](#provider-and-spider-support) for the supported subsets of QuickJS, modern JavaScript, Node, Python and Java/Dex.

### Does it run on Intel Macs?

No. Current releases target Apple Silicon only; the app and optional Android
Runtime are not shipped as an Intel or Universal Binary stack.

## Known limitations

- Java/Dex compatibility remains Experimental. The Managed API 35 profile has
  real Emulator/Bridge/Dex E2E evidence on one M1 / macOS 14.8.8 host; Managed
  Emulator E2E on macOS 12, 13, and 15 remains unverified.
- Legacy QuickJS, modern FongMi JavaScript, Python, Node, cloud storage and web sniffing cover selected interfaces. Upstream changes can affect compatibility.
- The standalone `lives` importer rejects multiple entries, nested or cyclic remote references and HLS segment manifests. Use the VOD configuration for multiple entries or dynamic providers.
- [Programme catch-up](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md) depends on source declarations, retention, time zones and guide coverage. Provider timeshift requires an explicit interface. Restarting a programme in progress requires explicit M3U start-over support. There is no universal continuous buffer.
- Experimental parser types 2/3 require matching Android JAR classes. Type 4 aggregates only type 0/1 parsers that match the flag, without recursion.
- Xtream `direct_source`, DRM licensing and DRM bypass are unsupported.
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

Compare the SHA-256 of your download with the [0.9.7 release verification record](Docs/RELEASE_VALIDATION_0.9.7.md). The signing and notarization results apply only to the published files listed there.

## Documentation

- [0.9.7 release notes](Docs/RELEASE_NOTES_0.9.7.md)
- [0.9.7 release verification and checksums](Docs/RELEASE_VALIDATION_0.9.7.md)
- [Release readiness](Docs/RELEASE_READINESS_0.9.7.md)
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
