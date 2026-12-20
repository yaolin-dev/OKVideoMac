# Changelog

## [Unreleased]

## [0.9.7] - 2026-12-20

- Keep visible posters in place while search results arrive. Apply the selected ranking at completion if the reader is still at the top.
- Resolve a click against the film under the pointer at mouse-down, even if ranking changes before release. Cancel the click if the film disappears or the pointer leaves the card.
- Keep loaded artwork on repeated updates and while a different resolution of the same image loads.
- Restore Home once at startup. Keep a valid category selection during background refresh and preserve filters, loaded pages and scroll position for the same query.
- Ignore whitespace and object key order in ordinary remote JSON refreshes. Changes to endpoints, parameters and site ordering still take effect.

See [release notes](Docs/RELEASE_NOTES_0.9.7.md) and [formal verification and checksums](Docs/RELEASE_VALIDATION_0.9.7.md).

## [0.9.6] - 2026-12-20

- Bound outstanding provider requests across successive searches and continuation pages.
- Restore local configuration and history before remote login, retain the selected source across asynchronous startup, and make history deletion and playback ownership consistent.
- Open the database off the main thread, defer inactive payloads, and index retained completion markers.
- Refine native settings navigation, filtering, scrolling, source inspection, backup and live guide controls.
- Track live-preview disk usage incrementally and separate startup, timeline and visible-frame diagnostics.
- Bundle 59,289 additional Han code points for offline subtitle fallback, preserving the original Noto font and existing subtitle modes.
- Add an illustrated three-step live-playback quick start and extend release regression checks.

See [release notes](Docs/RELEASE_NOTES_0.9.6.md) and [formal verification and checksums](Docs/RELEASE_VALIDATION_0.9.6.md).

## [0.9.5] - 2026-12-18

- Recover interrupted HLS VOD segments with a shared retry limit. Adapted from [#15](https://github.com/yaolin-dev/OKVideoMac/pull/15) by @alamo68.
- Keep the last seek and pause intent across recovery. Allow a manual retry when a provider returns an empty playback address.
- Support a verified secondary Node module and statically parse bundled companion configuration while preserving legacy scripts.
- Refresh the standard Android bridge, including QuickJS and Python runtime packaging. See the [permission changes and limitations](Docs/RELEASE_NOTES_0.9.5.md).


- Verify finite Matroska byte ranges and EOF before repairing omitted HTTP range metadata in the original bridge. Keep seek completion tied to actual playback and release optimistic targets on failure.

## [0.9.4] - 2026-11-13

- Keep playback responsive when dragging volume by isolating audio preferences and saving the final value after the gesture.
- Coalesce rapid subtitle and audio track changes, skip duplicate selections, and discard callbacks for retired playback sessions.
- With crash reporting enabled, include available original Objective-C exception details, the first throw stack, and a bounded sequence of sanitized operation types.

See [release notes](Docs/RELEASE_NOTES_0.9.4.md) and [release verification and checksums](Docs/RELEASE_VALIDATION_0.9.4.md).

## [0.9.3] - 2026-11-11

- Respect provider parser requirements, retain upstream errors, and validate ambiguous direct URLs with a bounded media probe.
- Recover supported static DASH transfers in Node and Android Java/Dex, including byte range and media identity verification and position recovery.
- Keep TMDB detail controls, episode shelves and resource labels stable during asynchronous loading.
- Refine live playback panels and add grouped channel selection with favorites, session recents and a now-playing locator.
- Drive scrolling danmaku with media time through seeks, fullscreen and display changes.
- Bundle Android Bridge 0.3.59 (71). See [release notes](Docs/RELEASE_NOTES_0.9.3.md).

**2026-11-05：0.9.2 / Build 198 已正式发布。** 签名、公证 Accepted、staple、Gatekeeper、安装、准确提交 CI 及 16 项匿名公开下载均通过。完整结果与 SHA-256 见[正式验证](Docs/RELEASE_VALIDATION_0.9.2.md)；下方历史记录保留各自范围。

## [0.9.2] - 2026-11-05

- Publish Build 198 from `2bee29fa0f33fb2bec2ccfc30c7c2191323140cc` after complete Release, Accepted, staple/Gatekeeper, exact-commit CI and 16 anonymous public-download checks. See [formal verification](Docs/RELEASE_VALIDATION_0.9.2.md).

- Build 198: make the real fullscreen fixture explicitly unhide/activate and verify its visible native window; record render-readiness diagnostics. Wait for current-request asynchronous episode feedback before the existing assertion. Preserve failed Build 197 evidence and rebuild through every distribution gate.

- Build 198: derive Android SPDX/CycloneDX aggregate versions and purls from the current Bridge versionName; reject stale versions, duplicate/missing aggregates and APK hash mismatches. Withdrawn Build 196 and the final tag confirmation are recorded in [readiness](Docs/RELEASE_READINESS_0.9.2.md).

- Restore history through the original provider request locator and stable file identity; retain progress on failures and isolate bounded Java/Dex provider recovery.
- Compact VOD/live controls and anchored status/recovery actions; keep native pointer input, hover volume and Picture in Picture behavior.
- Unify episode sorting, adjacent navigation and TMDB artwork for mixed numbered filenames and quality labels; retain original resource/history identities and season context.
- Restrict legacy local-file range compatibility to the explicitly selected Ali original TVBox line; preserve other routes and request ownership.
- Add subtitle encoding detection, per-subtitle encoding/font choices, a bundled CJK fallback font and sanitized diagnostics.
- Show a compact live programme summary with the playback controls, and retain episode lists and scroll position while season metadata arrives.


## [0.9.1] - 2026-11-01

- Recover history using scoped original file identity and fresh source parameters; preserve progress and network errors when restoration fails.
- Keep TMDB matches after detail enrichment and compare cross-script director identities safely; unify actor-work and home search presentation and top-left poster priority.
- Restore global and Node/QuickJS/Android search concurrency to 20; learn bounded local source latency/relevance, retain first-page budgets and load more automatically on scroll.
- Continue bounded EPG generation cleanup after refresh, cancellation and restart; cache repeated XMLTV timestamps and retain manual refresh/coalescing/backoff rules.
- Reduce redundant main-window updates, poster prefetch and automatic EPG imports during sensitive playback phases; replace idle player event polling with wakeup notifications.
- Preserve native seek ownership and confirmed history progress across rapid seeks, pause, replacement and close; retain mixed-extension decoded-video episode navigation.
- Add an opt-in per-playback media system-proxy setting and routing status, recover empty WoGG details, and cancel stale Android HTTP relay reads.
- Buffer three media seconds on identified Quark original-file bridge routes and refill earlier within existing cache budgets; keep other routes' buffering settings.
- Adapt the exact pinned CatPaw Quark/UC/Ali range helper to abort pending headers and body reads, bound retries and clean request-owned files without cancelling other readers; verify legacy cache upgrades.
- Add bounded numeric seek diagnostics, maintain 512 MiB poster disk storage, and retain source-scoped live-picture refresh with stop/retry and playback coordination.
- Use lightweight playback icons and consistent toolbar hover feedback; dismiss player panels on outside clicks and retain source/track/history controls.
- Align Android Bridge host and APK versions at 0.3.54 (66), enforce the package contract and preserve authorization continuity.
- Add credential-free CI for Core/Persistence Debug and Release, Node, offline/static, Android JVM and isolated App Release critical flows, with pinned tools and strict report validation. Pin the XCTest product/module names and all transitive C module maps and search paths explicitly so fresh Release test builds receive the required module maps without duplicating host package linkage; include module maps in reusable-build fingerprints. Install the complete SHA-verified XcodeGen distribution, including SettingPresets, and reject incomplete generated host settings before compilation.
- Release **0.9.1 / Build 182** passed local Release/native regression and exact-commit GitHub CI, Developer ID / Hardened Runtime, Apple Notarization **Accepted**, staple, Gatekeeper, desktop installation, and all 16 draft/public asset download checks. The stable feed and downloaded DMG signatures were independently verified. See [formal verification](Docs/RELEASE_VALIDATION_0.9.1.md) for checksums, failure handling and remaining limits.

## [0.9.0] - 2026-10-26

- Reorganize Settings and search, with bounded, cancellable configuration/live refresh, cache, backup, diagnostics and compatibility operations; preserve saved data and reject stale completions.
- Add TMDB matching, review and season/person details. Keep original source details by default; automatic TMDB presentation requires a saved credential and working API/image connections. Freeze layout at entry and retain explicit Original choices.
- Add DASH support with pinned FFmpeg/libxml2 provenance and restricted Android session routing; repair Bilibili streaming range, retry and resume ownership.
- Preserve visible live preview frames through scrolling, resizing and cache eviction; prioritize visible work with at most three independent captures, source quotas and scoped progress.
- Keep danmaku motion stable across window sizes, bound glyph preparation and preserve tracks during resize. Add real Android startup stages and truncated-text tooltips.
- Reject duplicate/empty provider category identities before native navigation; clear stale empty controls and preserve original request IDs.
- Preserve original crash release/build/UUID metadata during delayed uploads. Android Bridge is 0.3.50 / 62. User reports successful macOS 27.0.1 testing; formal tests, Developer ID/Hardened Runtime, Apple Accepted, staple, Gatekeeper, installation and all 16 public asset checks passed; see [verification](Docs/RELEASE_VALIDATION_0.9.0.md).

## [0.8.7] - 2026-10-17

- Add programme-aware live catch-up for declared M3U and TVBox/FongMi rules, date-based EPG, observed XMLTV history and credential-isolated Native Xtream archives. Bound playback to the selected programme, preserve seek ownership and provide replay, the next available programme and return to live. Server support and EPG coverage still determine availability.
- Add native Picture in Picture for video playback, retaining one mpv client/render context, subtitles, pause/return and playback when the main window closes. The dynamically checked private system interface is for Developer ID distribution; unavailable interfaces disable entry. Danmaku remains in the main player.
- Add Playback Information under Settings, with source media parameters, selected audio metadata, separately labelled bitrate/network statistics and sanitized copying. Detail specifications are session-only and scoped to the exact configuration, resource, line and episode.
- Unify responsive VOD/live/catch-up controls, channel and episode navigation, programme headers, narrow-window menus, seek feedback and fullscreen recovery. Refresh video dimensions when consecutive files have the same resolution.
- Show the native browser shell during startup, restore local content/theme before optional Android checks, remove the light titlebar split-section stripe with a continuous native backdrop, and retain recovery and initialization gates.
- Preserve single-click History/Favorites selection during progress refresh and defer row changes until native mouse tracking ends. Double-click and the Play button retain their existing playback behavior; Cmd/Shift and keyboard selection remain available.
- Keep the browser detail route, its scroll position and independent detail loading through playback preparation, failure, success and episode changes. Refresh Quark history through fresh detail and retain verified file identity instead of persisting expiring play tokens.
- Release **0.8.7 / Build 140** passed Release regression, Developer ID / Hardened Runtime, Apple Accepted, staple, Gatekeeper, installation and all 16 public asset checks. Android Bridge remains **0.3.48 / 60**, with pinned dependencies. See [formal verification](Docs/RELEASE_VALIDATION_0.8.7.md).

## [0.8.6] - 2026-10-14

- Configure consent-based crash uploads for the official DMG through an owner-only packaging input outside the checkout; public source keeps an empty endpoint. Management tokens never enter the App.
- Require valid public HTTPS ingest configuration for distribution, verify its absence from source archives and scan for Sentry management tokens.
- Clearly show unconfigured source builds and prevent enabling uploads there, while allowing existing consent to be revoked.
- Retain the released danmaku, native window and SDK timeout improvements; no dependency upgrade.
- Release tests, final App/helper backend source lines and UUIDs, signing/notarization, installation and all 16 public asset checks passed; see [formal verification](Docs/RELEASE_VALIDATION_0.8.6.md).

## [0.8.5] - 2026-10-14

- Add bounded local crash capture/recovery, consent controls and coordinated shutdown. This build has no remote crash-upload endpoint.
- Improve danmaku text rendering: preserve filled and colored glyphs, replace stroke outlines with a soft black shadow, and keep its logical size consistent at 1x and Retina 2x. This change was already present in the October 11 local danmaku test build; ordinary subtitle tracks have no new changes in this release. Thanks to [@luoxu1314](https://github.com/luoxu1314) for the CJK fill fix and rasterization regressions in [PR #9](https://github.com/yaolin-dev/OKVideoMac/pull/9). See the [release-note addendum](Docs/RELEASE_NOTES_0.8.5_ADDENDUM.md).
- Bound Android executable architecture inspection, preserve the selected SDK/AVD and allow retry after timeout.
- Preserve the native WindowGroup factory when gating recovery, allowing New Window after every browser window closes.
- Include static diagnostics SDK sources, notices, privacy resources and logical SBOM entries; validate exact final symbols without claiming complete third-party symbol coverage.
- Developer ID, Apple Accepted, staple, Gatekeeper, installation and all 16 public asset checks passed; see [formal verification](Docs/RELEASE_VALIDATION_0.8.5.md).

## [0.8.4] - 2026-10-09

- Release Build 137 passed Developer ID / Hardened Runtime, Apple Accepted, staple, Gatekeeper, final installation and all 16 published asset checks; see [formal verification](Docs/RELEASE_VALIDATION_0.8.4.md).
- Build 137 removes synchronous AppKit toolbar write-back from the browser
  window, avoiding reentry into SwiftUI toolbar/observer teardown. The macOS 27.0.1
  startup crash report motivates this fix; the user confirmed successful testing
  on the affected OS before formal release preparation.
- Give loading and empty home states their real SwiftUI title without exposing
  provider actions; keep Search and Detail toolbar ownership separate. Preserve
  macOS 12 support, independent materials, the zero-width split and stable sidebar button.
- Add real WindowGroup startup/navigation/reopen, stored configuration recovery,
  toolbar ownership and sidebar accessory lifecycle regressions. See
  [candidate readiness](Docs/RELEASE_READINESS_0.8.4.md).

## [0.8.3] - 2026-10-09

- Release Build 136 passed Developer ID / Hardened Runtime, Apple Accepted, staple, Gatekeeper and final publication checks; see [verification](Docs/RELEASE_VALIDATION_0.8.3.md).
- Remove the primary sidebar divider slot through public AppKit split APIs, preserving independent sidebar/detail materials and full-height titlebar coverage.
- Keep the sidebar toggle attached to the window across navigation; synchronize native controls and SwiftUI content during appearance changes.
- Restore native gray search styling, blue symbols and readable localized search hints.
- Classify missing Android Bridge APKs as resource failures and reject incomplete Release builds.

## [0.8.2] - 2026-10-08

- Release Build 135 repairs Android Runtime rebuild and recovery. Developer ID, Hardened Runtime, Apple Accepted, staple, Gatekeeper and final publication checks passed; see [verification](Docs/RELEASE_VALIDATION_0.8.2.md).
- Back up the private AVD compatibility fingerprint with the AVD, preventing stale system-image rejection after a rebuild.
- Record rebuild progress, restore matching original data after creation failure or interruption, and preserve failed new data for recovery.
- Freeze the selected system image during rebuild, preflight space on the AVD volume, and retain terminal failures in Settings.
- Keep existing SDK/image/ABI/emulator identity checks, private ADB keys, and other AVDs unchanged.


## [0.8.1] - 2026-10-08

- Fix previous/next navigation and autoplay when another episode in the same line has duplicate uploads; ambiguous adjacent uploads require a user choice.
- Add opt-in daily update checks, manual checking, playback-aware permission/reminders, and explicit download/install confirmation with Sparkle 2.10.0.
- Keep update installation and the ordinary relaunch helper mutually exclusive; installation waits for actual asynchronous cleanup.
- Fix CoreAudio Bluetooth device-change crashes using the #18383 backport and fault-tested failure cleanup.
- Release Build 134 for the stable HTTPS update feed; reject local/unconfigured update channels in distribution packages. Developer ID, Apple notarization, stapling and final artifact verification passed; see [formal verification](Docs/RELEASE_VALIDATION_0.8.1.md).

## [0.8.0] - 2026-10-01

Compared with published `v0.7.3` (Build 129). Release: **0.8.0 (Build 130)**.

### Added

- Selected Java/Dex TVBox configuration-card interactions with inline preparation,
  cancellation, owned native dialogs and Android configuration web pages. Web/form
  handoff is scoped to the current interaction and provider/JAR.
- Native playback authorization continuation: keep the original request through
  a delayed login window, then retry the same episode at most once after confirmation.
  Targeted login routes require the verified `[realm](auth)` configuration contract.
- Bounded, memory-only CatPaw search reuse (30-second TTL, 64 entries/5,000 items),
  identical active-search reuse, and recent-response-based ordering of Node attempts.

### Changed

- Search publishes the first results immediately and trailing batches on a 120 ms
  timer. All selected runnable providers still attempt page one; global and shared
  Node concurrency remain 20. Partial-result status explains unfinished providers.
- Separate Node cache revisions from configuration semantics and authorization
  identity. Cache writes invalidate reusable data without cancelling page-owned
  details; genuine provider changes preserve the route and allow retry.
- Adapt player title, volume, time and tools to window width. Full-screen video,
  subtitle and danmaku transforms no longer scale the sibling controls and panels.
- Use current-request mpv seek/restart events for seek readiness, accepting valid
  keyframe landing differences and rejecting events from an older seek.
- Android Dex Bridge: **0.3.45 (57) → 0.3.48 (60)**. App build: **129 → 130**.

### Fixed

- Configuration actions no longer wait indefinitely for a nonexistent window,
  refresh a departed category, replay a completed action, or steal a newer request.
  Ambiguous configuration/auth protocols and plain Cookie error text are not guessed.
- Prevent Node profile cache writes from replacing a provider or interrupting detail
  loading; account/configuration/endpoint changes still invalidate relevant caches.
- Fix clipped progress timestamps/tooltips and stale hover after dragging, focus,
  resize, media changes and full-screen transitions.
- Infer unambiguous numbered video-file sequences across different prefixes,
  descending lists and gaps in established sequences, grouped by season/version.
  Exclude non-main/audio/subtitle resources and avoid arbitrary duplicate-number
  selection; list inference does not create trusted persistent resource identities.
- Wait for history episode-list restoration before automatic continuation, show
  incomplete queue state, reload media on replay, and honor autoplay at a confirmed
  user-seek boundary while keeping premature EOF excluded.
- Recover an owned emulator after private ADB binding changes without launching a
  second copy of its AVD. Failed port probes no longer mean a port is free; diagnostic
  export uses recorded observations without starting ADB. Includes commit `5780acd`.

### Compatibility and release

- Apple Silicon / arm64 and macOS 12.0+ remain required. Java/Dex remains Experimental;
  configuration, authorization, Node and filename inference support bounded subsets.
- Full Guide, danmaku, source-aware History/Favorites and backup schema v4 were already
  published in 0.7.3. No new backup schema or native/Maven dependency upgrade is included.
- Formal 0.8.0 passed Developer ID signing, Apple notarization, stapling, Gatekeeper
  and fresh-installation smoke. Tag `v0.8.0` pins `b049b381db52b5bbbeec9cf58bf54a5bd50a4f39`;
  15 public assets include the DMG and corresponding source/SBOM/checksum material.
  See [release notes](Docs/RELEASE_NOTES_0.8.0.md),
  [validation](Docs/RELEASE_VALIDATION_0.8.0.md) and
  [file/commit preparation](Docs/RELEASE_PREPARATION_0.8.0.md).

## [0.7.3] - 2026-09-27

### Added

- Added a bounded native Full Guide for XMLTV and Native Xtream live sources. It
  uses virtualized rows, fixed time geometry, date navigation, Now repositioning,
  current-programme progress and independent channel/time-axis clipping.
- Added native danmaku playback for supported TVBox/CatPaw-style and Xtream
  sessions, including Bilibili XML import, XML/JSON payload parsing, source-provided
  services, automatic episode matching, explicit candidate selection and timing
  calibration.
- Added source-aware native History and Favorites lists. Portable backup schema v4
  carries stable favorite and danmaku identities without exporting runtime URLs,
  request headers, cookies, proxy leases or account credentials.

### Changed

- Reworked browsing, search, detail and long-series navigation around explicit
  request ownership, resumable pagination, bounded caches and source-preserving
  route state. Native lists and poster grids now share consistent hover, selection,
  keyboard and scrolling behavior.
- Refined the live and Guide interface with native date controls, programme detail,
  predictable source/group/channel restoration, row progress and content-only
  separators.
- Unified media identity, season/episode naming and continuation rules across
  details, history and playback. Volume and mute preferences are shared between VOD
  and live playback and restored before a new player becomes audible.
- Native Xtream VOD and live requests now honor the current system HTTP/HTTPS proxy
  within the media session. Short EPG is supported; catch-up/timeshift and
  `direct_source` remain outside the supported subset.
- Android Dex Bridge is now 0.3.45 (57), with provider lifecycle/epoch isolation and
  verified Dex/JAR caching. Quark authorization and transfer state use stricter
  request ownership and media-failure classification.

### Fixed

- Fixed stale detail/search/category responses, cancelled pagination work and late
  provider callbacks replacing a newer page or playback request.
- Fixed history resume selecting a resource by list position, stale cached episode
  metadata or an ambiguous movie/series match. Deleting or completing an entry is
  transactional and cannot be recreated by a late write from the same session.
- Fixed live logo reuse crashes, source restoration, full-screen aspect handling and
  cases where video/audio continued but the window could not leave full screen.
- Fixed danmaku animation jitter by driving motion from the display refresh,
  smoothing the player clock and caching rendered text bitmaps. Pause, buffering,
  seek and episode changes now have separate synchronization paths.
- Restored separators only between populated History and Favorites rows, while
  keeping empty-list regions free of grid lines.

### Compatibility and release

- Apple Silicon (`arm64`) and macOS 12.0 or later remain required.
- The Developer ID signed 0.7.3 distribution passed Apple notarization, stapling,
  Gatekeeper and final DMG installation smoke. Tag `v0.7.3` pins exact release
  commit `55ffa9d55faced404b20034d7cfe5bcfbc1be581`.
- See `Docs/RELEASE_NOTES_0.7.3.md` and `Docs/RELEASE_VALIDATION_0.7.3.md` for the
  final validation results, artifact hashes and known limitations.

## [0.6.1] - 2026-09-09

### Added

- Categorized Android Compatibility storage reporting for managed components,
  installation cache, user data and backups.
- Safe uninstall of recognized Android components managed by OKVideoMac, with
  estimated reclaimed space and later component reinstallation.

### Safety / Changed

- Preserve Android AVD/user data and login state, backing/encryption files, Android
  home, private ADB keys, user-data backups and runtime selection during component uninstall.
  External SDKs are excluded; Android user-data deletion is not offered.
- Require the OKVideoMac Android session to stop before uninstall, including External
  mode. Revalidate short-lived, single-use plans and use a separate Maintenance
  transaction for interrupted-operation recovery and pending cleanup.
- Preserve AVD backups when repair rollback cannot restore their contents; explicit
  External mode does not inherit a coexisting Managed generation's AVD context.

### Documentation

- Synchronize English and Simplified Chinese README facts and release metadata.
- Give existing Native Xtream support first-screen, provider-table and compatibility
  visibility. Xtream was introduced in 0.6.0 and is not a new feature in this patch.
- Document managed component storage, uninstall boundaries and retained user data.

See [0.6.1 release notes](Docs/RELEASE_NOTES_0.6.1.md). Apple Silicon / arm64,
macOS 12.0+. The Developer ID signed DMG passed Apple notarization (`Accepted`),
stapling, Gatekeeper and installation smoke tests; see the
[validation record](Docs/RELEASE_VALIDATION_0.6.1.md).

## [0.6.0] - 2026-09-09

### Added

- Native Xtream-compatible account authentication, Movies, Series, season/episode
  navigation, combined catalog search and Basic Live. Credentials stay in Keychain;
  persisted playback references and exports exclude account secrets.
- English and Simplified Chinese String Catalog UI, persistent language selection
  and restart/relaunch support.

### Playback and fixes

- Isolated Native Live static HTTP proxy/HTTPS CONNECT handling, normal 302 media
  redirects, bounded 60-second startup and conservative backup-HLS master selection
  preserving audio/subtitles. Existing imported Live and VOD startup policies remain.
- Request ownership and player-instance boundaries protect cancellation, switching
  and closing from stale events and transport-state contamination.
- Empty VOD metadata arrays now use existing catalog details; malformed metadata
  remains rejected.
- Grouped source configuration, content-sized player utility panels across window
  sizes, and reliable browser back-button hit targets and route updates.

- Android shutdown normalizes system directory aliases on both sides of its
  private-AVD check while retaining strict process ownership boundaries.

### Compatibility

- Existing TVBox/CatVod, CatPaw-style Node, QuickJS, Android csp_, direct/local media
  and imported Live retain their documented scope.
- Native Xtream EPG, catch-up/timeshift and direct_source were unsupported in 0.6.0; proxy
  and HLS support is deliberately bounded, not universal.
- Apple Silicon / arm64, macOS 12.0+. See Docs/RELEASE_NOTES_0.6.0.md for details.

## [0.5.0] - 2026-09-07

### Managed Android Runtime

- Added explicit **Managed Runtime** and **External SDK** modes. Managed remains
  the recommended default; existing and advanced users can explicitly retain a
  compatible Android SDK without being forced through a Managed download.
- Added versioned, atomic `runtime-selection.json` persistence and one-time
  migration of the historical SDK preference. Ambient `PATH`, `ANDROID_HOME`,
  Homebrew, and Android Studio discovery never silently change the selected
  mode.
- Added an on-demand Android compatibility component installer inside
  OKVideoMac. The first actual Java/Dex request is suspended while the user
  reviews licenses and installs; success resumes that same request.
- Added a production, immutable API 35 Google APIs arm64 profile with pinned
  Google Android artifacts and Azul Zulu JRE 17, exact sizes, SHA-256 hashes,
  license links, host allowlisting, and archive-layout limits.
- Added resumable downloads, truthful byte progress, disk preflight, staging,
  structure/version validation, immutable Runtime Generations, and atomic
  `current-runtime.json` activation. Failure and cancellation preserve the
  active Runtime and the separate AVD userdata.
- Added an installation single-flight independent of the existing Emulator
  startup single-flight. Concurrent Settings and Dex requests join one
  installation, then pass the Managed Environment Purity gate before Session.
- Added Settings install/update/repair states, explicit External SDK
  selection/confirmation, and path-free diagnostic output. External validation
  separates existing-AVD launch capability from Java/`avdmanager`-dependent
  create/repair capability.
- Added a strict compatibility fingerprint for the shared private AVD. Runtime
  source/identity, API, ABI, system image, schema, and Emulator compatibility
  mismatches fail closed without silently deleting or rebuilding userdata.
- API 35 remains an `evaluation` candidate and the shipped default managed
  profile. Real Emulator E2E is verified only on M1 / macOS 14.8.8; other
  supported macOS versions are not represented as field-verified.

### Fixed

- Replaced the Android Runtime's approximately 60-second ADB admission loop
  with a separate 180-second monotonic transport window; the existing Android
  guest boot wait begins only after the serial reaches `device`.
- Added a 20-second transient-offline grace period and one bounded, targeted
  reconnect whose result is retained independently in diagnostics.
- Isolated every OKVideoMac ADB operation and Emulator launch on a private,
  selected-SDK ADB server instead of sharing the global port 5037 daemon.
- Added one bounded host-to-software GPU fallback for an owned Emulator that
  stays offline for the complete transport window, and persist the backend
  that successfully reaches Runtime readiness.
- Added a recoverable private-AVD rebuild in Settings. It backs up only
  `OKVideoMac_Runtime` and never wipes userdata automatically or modifies other
  AVDs, Android Studio, global ADB, favorites, history, or normal settings.
- Includes the Emulator's official ADB-auth compatibility switch only for
  the private headless API 24–29 runtime, whose legacy boot-property path cannot
  provision a newly generated private host key. API 30+ authentication is
  unchanged.
- Replaced the custom primary sidebar with an AppKit source list on the native
  sidebar material, including semantic blue symbols, neutral selection, native
  search control sizing, and active/inactive window appearance.
- Matched App Store search cancellation: Escape first clears a non-empty query
  without dropping focus; a second Escape on the empty field exits search.

### Diagnostics and safety

- Record private ADB server identity, transport summaries, Emulator/port
  liveness, reconnect evidence, GPU fallback, and startup/cleanup milestones.
- Record the selected guest ADB authentication mode, whether compatibility was
  actually enabled, and why it was selected without logging key material.
- Preserve the 0.4.1 process ownership, PID birth identity, single-flight,
  port-conflict, stale-lock, adoption, and owned-only shutdown guarantees.
- Managed mode never invokes External Android tools; External mode never enters
  Managed installation admission. Switching modes requires a stopped Session.

### Quit and lifecycle

- Visible windows now leave the screen immediately after a confirmed App Quit,
  while required Player, history, Node, and owned Android Runtime cleanup
  continues in the background before AppKit completes process termination.
- Preserved the full healthy `adb emu kill` grace period. Only later fallback
  polling and escalation are shortened; `SIGTERM` and `SIGKILL` remain bounded
  last-resort paths after strict ownership validation.
- Repeated Quit requests share one termination operation. Cleanup remains
  limited to OKVideoMac-owned Emulator and private ADB processes and never
  targets unrelated Android Studio or user AVDs.

### Validation scope

- The complete macOS suite passes 649 tests (643 passed, 6 intentionally
  skipped); Android Runtime tests cover delayed transport, ADB isolation,
  bounded fallback, repair isolation, and 10-way concurrent startup.
- The local API 35 private-ADB A/B reaches `device`, and this release does not add
  the compatibility switch to API 30+. The user-specific API 24 / Emulator
  37.1.11 / M1 recovery result remains a real-machine validation item.

## [0.4.1] - 2026-09-06

### Fixed

- Fixed cases where an OKVideoMac-managed Android Runtime was mistaken for an
  unrelated Emulator after an App restart.
- Existing healthy or still-booting private runtimes are now adopted instead
  of launching a second instance of the same AVD.
- Concurrent Java/Dex requests now share one process-wide startup operation.
- Improved recovery when ADB is still starting, offline, or temporarily
  missing the expected Emulator transport.
- Normal App termination now closes the private Android Runtime, while a later
  launch can safely recover a runtime left by a crash or forced termination.

### Safety and release engineering

- Strengthened runtime ownership checks so Android Studio Emulators and other
  user AVDs are never targeted by OKVideoMac cleanup.
- Added PID-reuse protection and bounded, identity-verified shutdown fallback.
- Expanded Android Runtime lifecycle, adoption, shutdown, and concurrency
  regression coverage.
- Removed maintainer-machine paths from current public source and release
  tooling examples.

### Known limitations

- Apple Silicon (`arm64`) only; macOS 12 or later is required.
- Java/Dex compatibility remains Experimental and requires an external Android
  SDK, Emulator, and compatible arm64 system image.
- Third-party Spider and cloud interfaces can change independently.

## [0.4.0] - 2026-09-05

### Added

- Expanded selected TVBox/FongMi, QuickJS, CatPawOpen/Node, and Java/Dex
  compatibility while keeping Android Bridge optional and Experimental.
- Added portable configuration and history backup and restore.
- Added structured cloud authorization handoff so playback can resume after a
  required account sign-in.
- Added a native macOS window-sheet flow for configuration and authorization.
- Added deterministic Demo Source fixtures and original scenic media for
  privacy-safe documentation screenshots.

### Improved

- Search now isolates concurrent source sessions, preserves results when a
  running search is stopped, and gives Back, Escape, and Command-[ consistent
  navigation behavior.
- Detail loading and history replay retain the originating configuration,
  site, and request identity so late responses cannot replace newer content.
- Player lifecycle, buffering feedback, seeking, window restoration, and
  natural end-of-file auto-advance are more reliable.
- Long-series detail pages now paginate large episode sets and isolate stale
  detail responses during rapid navigation.
- Cloud configuration uses native macOS sheets with system focus, dimming,
  keyboard, and accessibility behavior.
- Live and on-demand transitions, configuration switching, favorites, and
  history restoration have stronger stale-request isolation.
- Live-TV grouping, channel switching, multi-line selection, and XMLTV EPG
  loading have clearer ownership and feedback.
- Toolbar placement, search progress, buttons, and page transitions use native
  macOS interaction semantics and honor Reduce Motion.

### Fixed

- Fixed missing or expired cloud credentials being shown as a generic player
  failure instead of opening the matching authorization flow.
- Fixed Quark reauthorization and Cookie rotation being mistaken for a new
  account, including safe discovery and reuse of existing transfer folders.
- Preserved exact transfer receipts so cleanup remains limited to the recorded
  saved file identifier and never scans or clears a whole cloud folder.
- Fixed structured authorization events being lost when the Node HTTP response
  and host-message channel completed at nearly the same time.
- Fixed search Back button visibility and reliability during rapidly updating
  aggregate searches.
- Fixed repeated or late search/detail/playback callbacks reclaiming a newer
  page, configuration, site, or player request.
- Fixed selected player teardown, seek confirmation, EOF, reopening, and live
  channel-switching edge cases.
- Fixed history and favorite restoration losing the source configuration that
  originally produced an item.

### Security and release engineering

- Hardened runtime, nested-code signing, source/SBOM verification, sensitive
  information scanning, and Android Bridge version/signature contracts remain
  enforced by the Release package gate.
- The public artifact pipeline now produces a minimal Developer ID-signed DMG
  and binds it to the exact source release, SBOMs, notices, and checksums.
- The final 0.4.0 Build 94 DMG was accepted by Apple notarization, stapled, and
  passed Gatekeeper. The release set is bound to exact commit
  `f93d74fed86e3e2ffcfa4888c521a10f8e3e86f3` and tag `v0.4.0`.
- Four SPDX/CycloneDX SBOMs, required notices, the internal ZIP identity carrier,
  the public DMG, and corresponding source are included in the outer manifest.

### Known limitations

- Apple Silicon (`arm64`) only; macOS 12 or later is required.
- Java/Dex compatibility requires an external Android SDK and emulator
  environment and remains experimental.
- Third-party Spider and cloud interfaces can change independently and may
  require future compatibility updates.
- TMDB metadata and detail enhancements are deferred to a future release.
- Large legacy database migrations can cause a one-time startup pause.
