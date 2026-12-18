# FongMi/TV `catvod` Source and Changes

Bridge 0.3.81 / code 93 rejects non-media responses and changed byte ranges
when reopening verified MP4 and Matroska files. The native reader controls
retries for continuous reads. An explicit seek shares one retry for temporary
failures across its verification requests. The bridge preserves upstream HTTP
errors and reserves the media-failure header for fixed host classifications.

Bridge 0.3.80 / code 92 preserves a terminal media-validation reason across the loopback response. A successful HTTP response containing an error body must not become a retryable gateway outage in the byte reader. Only fixed protocol reason codes are sent; no upstream message or provider identity becomes a control signal. The original package, certificate, permissions and playback engine are retained.

Bridge 0.3.79 / code 91 lets a compatible byte reader start a front-index MP4 on the original response. The first user seek verifies the byte coordinates and file length. An explicit empty-address response during opening ends that request so the user can retry with a fresh playback session.

Bridge 0.3.78 / code 90 can finish range verification on the first user seek using the same media session. A transient non-media read at a verified byte offset can be repeated once. Empty playback addresses are reported separately from provider and login errors.

Bridge 0.3.77 / code 89 adds bounded, verified ordinary MP4 range adaptation,
including a session-scoped tail-index cache capped at 32 MiB across sessions.
Independent byte-overlap and EOF observations share one concurrent deadline;
valid responses keep the existing path. A separate memory-only sparse body
cache is capped globally at 16 MiB and 1024 entries and retains observed bytes for separated
audio/video regions. Demand-driven 4 MiB windows publish at most 64 KiB at a
time, without waiting for a whole window. Three bounded workers share each
session's reads; the last reader detaching cancels work after a 250 ms grace,
and opening includes queue time in its 12-second budget. Once bytes arrive,
each idle read retains a 12-second bound; healthy slow windows are not cut
off solely because their total transfer takes longer. This is a host
adaptation: upstream Media3 MP4 reduces reopens by sample scheduling, while
its published MPV custom ISO stream is gated on optical-disc ISO inputs. Cancellation closes owned streams and interrupts
pending calls scoped to the disconnected request. Four workers and a bounded
16-entry queue absorb brief overlaps; queued time shares the request deadline,
and cancelled work is removed without interrupting reused workers;
transient range failures may retry once, without retrying authorization errors.
HTTP 200 non-media responses are not automatically replayed: they may represent
a failed provider action, and response text cannot establish safe retry behavior.
Capture buffers are synchronized with close without holding a lock across a
blocking upstream read; late reads cannot write into a released buffer.
In-flight small packets are available to readers under the same lock before a
cache block fills, without creating a cache entry for every packet.
UI handoff no longer waits for onDestroy, while interaction ownership remains
exclusive. Empty runtime IP addresses are omitted from login Cookie origins.
No player engine, permission, UID, or signing identity is added or changed.

Bridge 0.3.76 / code 88 extends the existing engine with scoped source HTTP
relay and media policy propagation. The policy follows the redirect ownership
and proxy selection model at TV `e296b5905ddb2ba34914f55c205b8cfb92279bc6`;
`HostRedirectPolicy`, `ProxyRedirectInterceptor` and `OkProxySelector` adapt
host fallback routing without disabling platform TLS. HLS/DASH child resources,
Range framing and cancellation retain the immutable source context. Typed,
bounded media-failure evidence supports host recovery without reading provider
log text. Source Cookie state is isolated; no new engine, UID or permission is
introduced. This is a local adaptation, not a replacement upstream snapshot.
This supersedes the native/Node/direct-media limitation noted for 0.3.62 below.


Bridge 0.3.65 / code 77 adds a plugin-only Application metadata view for FongMi 5.8.9 package, version and label queries. Real signing, UID, private storage and system operations stay with the original host. ACCESS_NETWORK_STATE is declared for normal plugin initialization; storage permissions are unchanged. No second engine is loaded. Device fixtures verify metadata isolation, unchanged private-file access and UI lifecycle. Android framework callbacks retain the installed identity, verified with a real Toast. Actual playback is a separate installation gate.

Bridge 0.3.64 / code 76 passes Application to Spider.init, matching the pinned FongMi JarLoader. Provider services are assigned first; UI interactions retain the existing owned Activity mechanism. The synthetic DEX matrix fixture verifies Application identity and pre-initialized services. It does not override plugin-defined host restrictions.

Bridge 0.3.63 / code 75 aligns Spider default empty JSON, two-to-three-argument search delegation and the default 404 proxy with FongMi/TV `ef969cb6f5ed75abd167c5d47fac1b19ceecd807`. Reflection unwraps the original init exception; only an absent optional Init class is ignored. Bounded error cause reporting retains diagnostic type information without interpreting provider log text as control flow. This is a local protocol alignment, not a wholesale replacement of the imported source baseline below.

Bridge 0.3.62 / code 74 captures source-selected DNS, proxy rules and request
headers in each provider capability. ConfigurationHostPolicy applies this
immutable snapshot under its full-call lease, rolls back failed changes and
closes obsolete live subscriptions before a policy switch. Network changes
invalidate idle SDK/player/host-download connections. `OkHttp.hostBuilder`
adds source DNS/proxy/header routing to host-owned JAR and script downloads
while keeping platform TLS verification. Mac source settings are local to the
configuration UUID; native/Node/direct-media traffic and initial Mac script
inspection retain their existing transports. Header matching includes the
upstream literal-substring rule. Display labels do not change policy identity.
This is an integration against TV `5bf18d6ae8b0ccd9b753ef98f932838de2eb7254`;
no new upstream CatVod source snapshot is claimed.

Bridge 0.3.59 / code 71 preserves complete dynamic live documents, scopes live initialization/invocation to the provider proxy lease, and issues bounded per-route media capabilities with the original owner and channel headers. The upstream Spider liveContent signature remains unchanged.

- Upstream repository: <https://github.com/FongMi/TV>
- Fixed upstream commit: `5fdff00a602dc56e8ba756174daef20edab024f2`
- Original path: `catvod/src/main`
- Local copied path: `Helpers/AndroidDexBridge/catvod/src/main`
- Original and local license: `GPL-3.0-only`
- Copy/change baseline: OKVideoMac 0.3.20, committed 2026-08-08
- Source availability: the complete local corresponding source is tracked at
  the local path above; the fixed original is available at the upstream commit.

## Actual differences from upstream

Bridge 0.3.58 / code 70 adapts the Web / WebActivity contract at TV
`5bf18d6ae8b0ccd9b753ef98f932838de2eb7254` without copying its global browser
cookie jar. `BridgeProviderWebRequest` validates bounded groups and same-origin
changed-cookie completion. `BridgeWebProfile` uses AndroidX WebKit 1.18.0,
keeps exact provider profiles, and synchronizes canonical attributes with the
scoped Net store. Native revisions, delta writes and explicit callback completion
preserve deletion and ownership. `BridgeConfigurationWebView` manages owned JS
prompts; action and playback paths retain their no-replay / one-continuation
contracts. JS/Python user-agent suppliers match the browser. Legacy web-entry
failures propagate to callers. Global CookieManager fallback and partition-key
flattening are absent.


Bridge 0.3.56 / code 68 copies the 14 Java/Python files from `chaquo/src/main`
at TV `5bf18d6ae8b0ccd9b753ef98f932838de2eb7254`; original per-file SHA-256 values
are retained in `python/upstream-lock.json`. `Platform` supports the built-in host
APK and pinned native preloads. `Loader` and `Spider` retain public overloads while
adding scoped state, source loading and invocation lifetime. `Invocation` provides
trace-based cancellation and per-call budgets; `SourceLoader` and `BridgePythonSources`
verify the original root bytes and bound relative imports. `Streams` bounds each
pull and permits cleanup after close; dialogs require the exact active owner.

The native producer is FongMi/python-android v1.1.0 at
`4cabf1d1bce37d1fc517d939c54b8087af8f9cd3`, using CPython 3.10.22 and Chaquopy 17.2.0.
`python_runtime_archive.py` retains the upstream SONAME adaptation and verifies the
final APK, including ELF LOAD/RELRO alignment. The C++ runtime is relinked from
hash-pinned NDK 29 archives with the original emulated TLS implementation exported.
Requirements are pinned offline; original wheels and corresponding sources are
retained. Build-only pip origins, yapftests and Crypto/SelfTest are excluded.
The cryptography OpenSSH header is a public format constant, not key material;
its equivalent concatenated-byte representation has pinned input/output hashes in
the recipe and packaged metadata. Real generated RSA/Ed25519 keys verify behavior.
No upstream key fixture is transformed or shipped in the runtime.

Bridge 0.3.55 / code 67 adds a modern JavaScript provider route using the pinned
FongMi `quickjs` engine. `BridgeJavaScriptModule` verifies the host-inspected
HTTP graph, bounds downloads, and cancels its own pending work on close.
`BridgeJavaScriptSpider` supplies scoped storage and cookies, optional function
JAR classes, and exact-owner structured dialogs. `DexSpiderRegistry` routes JS
proxy calls to their provider owner without requiring a synthetic JAR. The macOS
syntax planner selects the engine before execution and retains the native legacy
route; failures never trigger a second engine execution. Browser cookie handoff
and live JS danmaku are not included in this integration.

Bridge 0.3.54 / code 66 imports the same pinned 2026-11-18 network classes:
`OkHttp`, `OkProxySelector`, `OkAuthenticator`, `ProxyRedirectInterceptor`, and
request/auth/response interceptors. Their per-chain proxy APIs require official
OkHttp 5.5.1. The build uses API 37.0 / build-tools 37.0.0, AGP 9.5.1 and the
SHA-256-locked Gradle 9.6.0 wrapper; JDK 17, minSdk 24 and app targetSdk 27 remain.
Release JVM tests are explicitly enabled under AGP 9's changed default.

Local networking adaptations retain atomic DNS alias replacement and add lazy
DoH initialization. `Net` leaves redirect processing to the CatVod interceptor
when installed, so automatic OkHttp redirects cannot bypass proxy/auth policy.
After proxy rules are cleared and re-added, SOCKS authentication is restored;
HTTP/SOCKS credentials match the actual proxy port and SOCKS credentials are not
returned for an HTTP authentication request. Existing public overloads remain.

`BridgeSiteCookies` implements per-configuration/artifact/site cookie storage
for Java spiders. Domain, host-only, path, Secure and expiry matching use OkHttp;
only persistent cookies survive a process restart. Explicit `Net.session()`
cookies remain separate and disappear with the session. No global WebView cookie
jar is shared between unrelated providers. Modern JS provider routing followed in
0.3.55; browser cookie handoff remains separate integration work.


Bridge 0.3.52 / code 64 additionally dispatches `sniffer` and `isVideo` to the
selected Spider's `manualVideoCheck` and `isVideoFormat`. Default false and
provider overrides are verified by Release JVM contract tests.

The 2026-11-20 compatibility update additionally imports `Net*`, `CacheOptions`,
`Download`, `Task`, `Local`, `Dialog`, `CallTimeout`, and `Runtime` from fixed
upstream commit `5bf18d6ae8b0ccd9b753ef98f932838de2eb7254` (same GPL-3.0-only
license). Both upstream snapshots and the complete modified local sources are
included in the source release. `HostStorageKey` supplies SHA-256 naming locally;
`Json.strict` and `Path.requireSpace/chmod` adapt the new network implementation
to the retained old host. The original `Spider.client()` ABI remains available.

`Spider` now binds per-configuration `Net` and `Local` instances, exposes the
new proxy URL/activity/lifecycle methods, and closes owned network work on
destruction. The Bridge routes `do=jar` only to the exact owner site. Android
QuickJS evaluation and structured CatVod dialogs are implemented in Bridge
0.3.53 / code 65. Live `spider://` danmaku streams still require integration;
unavailable components fail explicitly instead of fabricating success.

The same pinned 2026-11-18 upstream adds `Crypto`, `Archive`, `Decoder`,
`PackageAbi`, `RuntimeModule`, runtime interfaces, `Auth.Context`, and `Js`.
`Crypto` constructs PEM header labels from their runtime key type; no key is
embedded. A generated-key test checks parsing against Android's independent Cipher.
`Archive` checks replacement/parent creation rather than swallowing file errors;
`Path.requireSpace` handles not-yet-created directories and `readOrThrow`
preserves I/O failures. Public atomic-write, byte-stream, size and folder helpers
are exposed, and `chmod(File)` has upstream's File return descriptor. Failed moves
throw without deleting the source; atomic write cancellation preserves the target.
Permissions stay owner-scoped. `UriUtil`, `Trans.convert`, and `Json.link` match the
pinned public API while retaining the older host's `Path.jpa` entry point. Built-in RuntimeModule registration accepts only host
classes with the matching classloader; upstream external module checks remain.
The DEX loader uses the runtime module's parent loader.

`BridgeStructuredDialog` adapts the pinned TV `SpiderDialog` using platform
widgets and ZXing. It retains validation, callback patching, and lifecycle
cleanup, and binds the owning interaction before Spider initialization.
The copied QuickJS host maps storage to configuration/site/artifact scope while
preserving public `siteKey`. JNI and Chicory are built from pinned vendored source;
see `quickjs/upstream-lock.json`. Java 21 patterns are expressed in Java 17.

`catvod/src/main/java/com/github/catvod/net/Proxy.java` changes the initial
proxy port from `-1` to `9978`. A four-line local comment explains that the
macOS Android bridge requires a stable emulator port and that runtime startup
may later override the value.

`catvod/src/main/java/com/github/catvod/net/OkDns.java` adds an atomic
`replaceAll` operation and changes the alias table to an immutable volatile
snapshot. The Bridge uses this to replace, rather than merge, top-level
TVBox `hosts` mappings when the active configuration changes while allowing
same-configuration Spider calls to continue concurrently.

`catvod/src/main/AndroidManifest.xml` differs only by a final newline.

No upstream copyright or license header is replaced. The directory is copied
and modified FongMi/TV source and remains governed by `GPL-3.0-only`.

## Proxy response ABI (Build 234)

The original bridge includes unmodified NanoHTTPD 2.3.1 to satisfy the upstream response class ABI. `ProxyResponse` adapts the two proxy array forms to the existing streaming relay, preserves fixed/chunked framing and Range boundaries, and closes the response and its data once. Reference: FongMi/TV `e296b5905ddb2ba34914f55c205b8cfb92279bc6`, `app/src/main/java/com/fongmi/android/tv/server/process/Proxy.java`. No additional engine, server, permission or provider-specific production branch.
