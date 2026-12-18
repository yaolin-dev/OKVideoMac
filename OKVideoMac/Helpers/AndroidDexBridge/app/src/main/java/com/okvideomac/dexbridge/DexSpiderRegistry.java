package com.okvideomac.dexbridge;

import android.content.Context;

import com.github.catvod.crawler.Spider;
import com.github.catvod.net.OkHttp;

import org.json.JSONArray;
import org.json.JSONObject;
import org.json.JSONTokener;

import java.io.File;
import java.io.InputStream;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.locks.ReentrantLock;

import dalvik.system.DexClassLoader;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

final class DexSpiderRegistry {
    private static final long PLAYBACK_HANDOFF_CACHE_MS = 30_000L;
    // com.github.catvod.Proxy stores one process-global port. Serialize only
    // TVBox playerContent resolution so two sites can never steal the active
    // compatibility-proxy owner from each other.
    private static final ReentrantLock PLAYER_CONTENT_PROXY_LOCK =
            new ReentrantLock(true);
    private static volatile DexSpiderRegistry instance;

    private final Context context;
    private final OkHttpClient httpClient;
    private final VerifiedDexJarCache jarCache;
    private final ConfigurationHostPolicy hostPolicy;
    private final ProviderLifecycle lifecycle = new ProviderLifecycle();
    private final LiveDanmakuRegistry liveDanmaku = new LiveDanmakuRegistry();
    private final Map<String, DexClassLoader> loaders = new ConcurrentHashMap<>();
    private final Map<String, Spider> spiders = new ConcurrentHashMap<>();
    private final Map<String, BridgeSiteCookies> cookieStores = new ConcurrentHashMap<>();
    private final Map<String, Method> proxyMethods = new ConcurrentHashMap<>();
    private final Map<String, Object> spiderLocks = new ConcurrentHashMap<>();
    private final Map<String, Object> loaderLocks = new ConcurrentHashMap<>();
    private final Map<String, PlaybackLock> playbackLocks =
            new ConcurrentHashMap<>();
    private final Map<String, CachedPlayback> completedPlaybacks =
            new ConcurrentHashMap<>();

    private DexSpiderRegistry(Context context) {
        this.context = context.getApplicationContext();
        this.httpClient = OkHttp.hostBuilder().build();
        this.jarCache = new VerifiedDexJarCache(
                new File(context.getCacheDir(), "jars")
        );
        this.hostPolicy = new ConfigurationHostPolicy(
                hosts -> OkHttp.dns().replaceAll(hosts), ConfigurationNetworkPolicy::apply
        );
    }

    static DexSpiderRegistry get(Context context) {
        if (instance == null) {
            synchronized (DexSpiderRegistry.class) {
                if (instance == null) instance = new DexSpiderRegistry(context);
            }
        }
        return instance;
    }

    ConfigurationHostPolicy.Lease acquireSourceNetwork(String configurationID, List<String> hosts,
            ConfigurationNetworkPolicy network) throws InterruptedException {
        return hostPolicy.acquire(configurationID, hosts, network);
    }

    BridgeSiteCookies sourceNetworkCookies(String scope) {
        return siteCookies("host-network:" + scope);
    }

    Object invoke(JSONObject payload) throws Exception {
        String method = requireString(payload, "method");
        JSONArray arguments = payload.optJSONArray("arguments");
        if (arguments == null) arguments = new JSONArray();
        if ("danmakuOpen".equals(method) || "danmakuPoll".equals(method) || "danmakuClose".equals(method)) {
            BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.bind(payload, jarKey(payload));
            String token = arguments.getString(0);
            if ("danmakuPoll".equals(method)) return liveDanmaku.poll(token, owner);
            if ("danmakuClose".equals(method)) { liveDanmaku.close(token, owner); return JSONObject.NULL; }
            String id = LiveDanmakuRegistry.sourceID(arguments.getString(1), owner.siteKey);
            JSONObject snapshot = new JSONObject(payload.toString());
            return liveDanmaku.open(token, owner, entry -> {
                try (ProviderLifecycle.Lease lease = lifecycle.acquire(owner.jarKey, false);
                     ConfigurationHostPolicy.Lease hosts = hostPolicy.acquire(owner.configurationID, owner.hosts, owner.networkPolicy)) {
                    entry.subscribe(emit -> spider(snapshot).danmaku(id, emit));
                }
            });
        }
        liveDanmaku.beforeInvoke(requireString(payload, "configurationID"),
                ConfigurationHostPolicy.hostMappings(payload.optJSONArray("hosts")), ConfigurationNetworkPolicy.fromRequest(payload),
                jarKey(payload), "destroy".equals(method));
        try (ProviderLifecycle.Lease lease = lifecycle.acquire(jarKey(payload), "destroy".equals(method))) {
            if ("destroy".equals(method)) {
                String siteKey = requireString(payload, "siteKey");
                destroySpider(payload, siteKey);
                return JSONObject.NULL;
            }
            try (ConfigurationHostPolicy.Lease ignored = hostPolicy.acquire(payload)) {
                return invokeWithHostPolicy(payload, method, arguments);
            }
        }
    }

    private Object invokeWithHostPolicy(
            JSONObject payload,
            String method,
            JSONArray arguments
    ) throws Exception {
        BridgeProviderOwnerRegistry.Binding providerOwner =
                BridgeProviderOwnerRegistry.bind(payload, jarKey(payload));
        if ("danmaku".equals(method)) {
            return invokeDanmaku(payload, arguments, providerOwner);
        }
        if ("parse".equals(method)) {
            PLAYER_CONTENT_PROXY_LOCK.lockInterruptibly();
            try (FongMiCompatProxyServer.Lease ignored = FongMiCompatProxyServer.acquire(context, providerOwner)) {
                Object value = invokeParser(payload, arguments);
                return BridgeMediaSessionRegistry.securePlaybackResult(value, false, null, providerOwner);
            } finally {
                PLAYER_CONTENT_PROXY_LOCK.unlock();
            }
        }
        if ("live".equals(method)) {
            PLAYER_CONTENT_PROXY_LOCK.lockInterruptibly();
            try (FongMiCompatProxyServer.Lease ignored = FongMiCompatProxyServer.acquire(context, providerOwner)) {
                // A document is not a JSON scalar: JSONTokener accepts and
                // truncates unquoted TXT/M3U at the first token.
                String document = spider(payload).liveContent(arguments.getString(0));
                return document == null ? "" : document;
            } finally { PLAYER_CONTENT_PROXY_LOCK.unlock(); }
        }
        if ("liveMedia".equals(method)) {
            JSONArray routes = arguments.getJSONArray(0);
            if (routes.length() > 512) throw new IllegalArgumentException("Too many live media routes");
            JSONArray secured = new JSONArray();
            for (int index = 0; index < routes.length(); index++) {
                JSONObject route = routes.getJSONObject(index);
                JSONObject value = new JSONObject().put("parse", 0).put("url", route.getString("url"))
                        .put("header", route.optJSONObject("header"));
                JSONObject result = (JSONObject) BridgeMediaSessionRegistry.securePlaybackResult(value, false, null, providerOwner);
                secured.put(result.getString("url"));
            }
            return secured;
        }
        if (requiresDialogHandoff(payload, method)) {
            BridgeActivity.prepareDialogHandoff(
                    context,
                    payload.optString("interactionID", ""),
                    !observesOptionalUI(payload, method)
            );
        }
        // init() may create a structured login dialog. Bind its Activity to the
        // request before constructing the Spider, just as for the method call.
        Spider spider = spider(payload);
        if ("play".equals(method)) {
            return invokePlayer(payload, spider, arguments, providerOwner);
        }
        String raw;
        switch (method) {
            case "init":
                return new JSONObject();
            case "home":
                raw = spider.homeContent(arguments.optBoolean(0, true));
                break;
            case "homeVod":
                raw = spider.homeVideoContent();
                break;
            case "category":
                raw = spider.categoryContent(
                        arguments.getString(0),
                        arguments.optString(1, "1"),
                        arguments.optBoolean(2, false),
                        stringMap(arguments.optJSONObject(3))
                );
                break;
            case "detail":
                List<String> detailIDs = stringList(arguments, 0);
                raw = ProviderDetailRecovery.supports(payload.optString("api"), detailIDs)
                        ? recoverNavigationDetail(payload, detailIDs)
                        : spider.detailContent(detailIDs);
                raw = OriginalResourceMetadata.annotate(payload.optString("api"), raw);
                break;
            case "search":
                if (arguments.length() > 2) {
                    raw = spider.searchContent(
                            arguments.getString(0),
                            arguments.optBoolean(1, false),
                            arguments.optString(2, "1")
                    );
                } else {
                    raw = spider.searchContent(
                            arguments.getString(0),
                            arguments.optBoolean(1, false)
                    );
                }
                break;
            case "sniffer":
            case "isVideo":
                return invokeVideoCheck(spider, method, arguments.optString(0, ""));
            case "action":
                ProviderMediaEpoch.advance(providerOwner.jarKey);
                raw = spider.action(arguments.getString(0));
                break;
            default:
                throw new IllegalArgumentException("Unsupported method: " + method);
        }
        return decodeRawResult(raw);
    }

    static boolean invokeVideoCheck(Spider spider, String method, String url) throws Exception {
        if ("sniffer".equals(method)) return spider.manualVideoCheck();
        if ("isVideo".equals(method)) return spider.isVideoFormat(url);
        throw new IllegalArgumentException("Unsupported video check: " + method);
    }

    private Object invokeParser(JSONObject payload, JSONArray arguments) throws Exception {
        JSONObject selected = arguments.getJSONObject(0);
        JSONArray parsers = arguments.getJSONArray(3);
        LinkedHashMap<String, String> json = new LinkedHashMap<>();
        LinkedHashMap<String, HashMap<String, String>> mix = new LinkedHashMap<>();
        for (int i = 0; i < parsers.length(); i++) {
            JSONObject item = parsers.getJSONObject(i);
            String name = item.getString("name");
            String url = item.optString("url");
            String ext = item.optJSONObject("ext") == null ? "{}" : item.getJSONObject("ext").toString();
            HashMap<String, String> entry = new HashMap<>();
            entry.put("type", String.valueOf(item.getInt("type")));
            entry.put("url", url);
            entry.put("ext", ext);
            mix.put(name, entry);
            if (item.getInt("type") == 1) {
                int query = url.indexOf('?');
                if (!"{}".equals(ext) && query >= 0) {
                    String encoded = android.util.Base64.encodeToString(ext.getBytes(java.nio.charset.StandardCharsets.UTF_8),
                            android.util.Base64.URL_SAFE | android.util.Base64.NO_WRAP);
                    url = url.substring(0, query + 1) + "cat_ext=" + encoded + "&" + url.substring(query + 1);
                }
                json.put(name, url);
            }
        }
        Object result = JarParserInvoker.invoke(loader(payload, jarKey(payload)), selected.getInt("type"),
                selected.getString("url"), selected.getString("name"), arguments.optString(2),
                arguments.getString(1), json, mix);
        return result instanceof String ? decodeRawResult((String) result) : result;
    }

    private Object invokeDanmaku(JSONObject payload, JSONArray arguments,
                                 BridgeProviderOwnerRegistry.Binding owner) throws Exception {
        Map<String, String> params = DanmakuProxyRequest.parameters(arguments.getString(0),
                arguments.optString(1), arguments.optString(2));
        loader(payload, jarKey(payload));
        Object[] response = proxy(owner, params);
        if (response == null || response.length < 3 || !(response[0] instanceof Number)
                || ((Number) response[0]).intValue() < 200 || ((Number) response[0]).intValue() >= 300
                || !(response[2] instanceof InputStream)) {
            throw new IllegalStateException("Source danmaku proxy failed");
        }
        try (InputStream input = (InputStream) response[2];
             java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192];
            int count;
            while ((count = input.read(buffer)) != -1) {
                if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                if (output.size() + count > 4 * 1024 * 1024) throw new IllegalStateException("Danmaku response too large");
                output.write(buffer, 0, count);
            }
            String body = output.toString("UTF-8");
            Object decoded = body.trim().startsWith("<") ? body : decodeRawResult(body);
            return secureDanmakuURLs(decoded, owner, 0);
        }
    }

    private Object secureDanmakuURLs(Object value, BridgeProviderOwnerRegistry.Binding owner, int depth) throws Exception {
        if (depth > 8) throw new IllegalStateException("Danmaku response nesting too deep");
        if (value instanceof JSONArray) {
            JSONArray array = (JSONArray) value;
            if (array.length() > 2000) throw new IllegalStateException("Too many danmaku sources");
            for (int i = 0; i < array.length(); i++) array.put(i, secureDanmakuURLs(array.get(i), owner, depth + 1));
        } else if (value instanceof JSONObject) {
            JSONObject object = (JSONObject) value;
            java.util.Iterator<String> keys = object.keys();
            while (keys.hasNext()) {
                String key = keys.next();
                Object child = object.get(key);
                if (child instanceof String && ("url".equals(key) || "xml".equals(key) || "danmaku".equals(key))) {
                    JSONObject envelope = new JSONObject().put("url", child);
                    Object secured = BridgeMediaSessionRegistry.securePlaybackResult(envelope, false, null, owner);
                    if (secured instanceof JSONObject) object.put(key, ((JSONObject) secured).opt("url"));
                } else if (child instanceof JSONObject || child instanceof JSONArray) {
                    object.put(key, secureDanmakuURLs(child, owner, depth + 1));
                }
            }
        }
        return value;
    }

    /** Executes a verified login as a child of the original playback owner.
     * Does NOT rebind the interaction to the configuration site or invoke RPC.
     * Candidates come from the host's same-configuration, same-JAR site list.
     */
    boolean presentPlaybackLogin(JSONObject payload, Object result) throws Exception {
        String realm = TVBoxAuthorizationRoute.realm(result);
        if (realm.isEmpty()) return false;
        JSONObject candidate = TVBoxAuthorizationRoute.candidate(payload);
        if (candidate == null) return false;
        String id = payload.optString("interactionID");
        if (!BridgeInteractionRegistry.ownsLatest(id) || BridgeInteractionRegistry.terminal(id)) return false;
        JSONObject child = new JSONObject(payload.toString());
        child.put("siteKey", candidate.getString("siteKey"));
        child.put("api", candidate.getString("api"));
        child.put("ext", candidate.optString("ext"));
        liveDanmaku.beforeInvoke(requireString(payload, "configurationID"),
                ConfigurationHostPolicy.hostMappings(payload.optJSONArray("hosts")), ConfigurationNetworkPolicy.fromRequest(payload),
                jarKey(payload), false);
        try (ProviderLifecycle.Lease lease = lifecycle.acquire(jarKey(payload), false);
             ConfigurationHostPolicy.Lease ignored = hostPolicy.acquire(payload)) {
            Spider config = spider(child);
            Object category = decodeRawResult(config.categoryContent(realm, "1", false, new HashMap<>()));
            if (!TVBoxAuthorizationRoute.advertisesLogin(realm, category)) return false;
            if (!BridgeInteractionRegistry.ownsLatest(id) || BridgeInteractionRegistry.terminal(id)
                    || Thread.currentThread().isInterrupted()) throw new java.util.concurrent.CancellationException();
            BridgeActivity.prepareDialogHandoff(context, id, false);
            config.detailContent(java.util.Collections.singletonList(realm));
            return true;
        }
    }

    private void destroySpider(JSONObject payload, String siteKey) {
        String key = spiderKey(payload, siteKey);
        Object lock = spiderLocks.computeIfAbsent(key, ignored -> new Object());
        synchronized (lock) {
            ProviderMediaEpoch.advance(jarKey(payload));
            Spider removed = spiders.remove(key);
            if (removed != null) { try { removed.close(); } finally { removed.destroy(); } }
            completedPlaybacks.keySet().removeIf(
                    item -> item.startsWith(key + "\u0000")
            );
        }
    }

    // Opt-in only for TVBox foreground selections/actions. Background reads
    // and playback retain their existing contracts.
    static boolean observesOptionalUI(JSONObject payload, String method) {
        return payload.optBoolean("monitorsAuthorization", false)
                && payload.optBoolean("observesOptionalUI", false)
                && ("detail".equals(method) || "action".equals(method));
    }

    static boolean requiresDialogHandoff(
            JSONObject payload,
            String method
    ) {
        if (!"detail".equals(method)
                && !"action".equals(method)
                && !"play".equals(method)) {
            return false;
        }
        // The host owns action semantics and sends these request-scoped
        // signals. A monitored request is not automatically a UI request:
        // explicit command/immediate actions must be allowed to return without
        // creating a disposable Activity or entering the provider-UI grace
        // period. All other interactive kinds may hand off to provider UI.
        // Never infer this behavior from source keys, API class names,
        // domains, localized labels, or provider names.
        if (!payload.optBoolean("monitorsAuthorization", false)) return false;
        if (observesOptionalUI(payload, method)) return true;
        String interactionKind = payload
                .optString("interactionKind", "")
                .trim()
                .toLowerCase(Locale.ROOT);
        // A monitored playerContent call owns the same disposable Activity as
        // any other interactive provider request. Several cloud providers
        // synchronously wait inside playerContent while their native login UI
        // is visible; excluding playback here splits that one invocation into
        // unrelated action/UI requests and loses the eventual media result.
        // The declared kind remains "playback" throughout -- UI visibility is
        // presentation state and never rewrites action semantics.
        return !"command".equals(interactionKind)
                && !"immediate".equals(interactionKind);
    }

    private Object invokePlayer(
            JSONObject payload,
            Spider spider,
            JSONArray arguments,
            BridgeProviderOwnerRegistry.Binding providerOwner
    ) throws Exception {
        PLAYER_CONTENT_PROXY_LOCK.lockInterruptibly();
        try {
            String siteKey = requireString(payload, "siteKey");
            String playbackKey = spiderKey(payload, siteKey)
                    + "\u0000" + arguments.optString(0, "")
                    + "\u0000" + arguments.optString(1, "");
            boolean refreshRequested = requestsPlaybackRefresh(payload);
            JSONObject siteHeaders = payload.optJSONObject("siteHeaders");
            if (refreshRequested) completedPlaybacks.remove(playbackKey);
            CachedPlayback cached = refreshRequested
                    ? null
                    : takeCompletedPlayback(playbackKey);
            if (cached != null) {
                return decodeCurrentPlayback(cached.raw, false, siteHeaders, providerOwner, cached.epoch, arguments.optString(0, ""));
            }

            PlaybackLock lock = retainPlaybackLock(playbackKey);
            try {
                synchronized (lock) {
                    // The original Mac request remains inside playerContent while
                    // an Android login dialog is visible. A non-refresh retry may
                    // consume that completed handoff. A true same-resource refresh
                    // always bypasses it so an expiring signature is regenerated.
                    // Repeat the invalidation while holding the per-resource lock:
                    // a normal invocation that was already in flight may have
                    // populated the handoff cache after the optimistic removal
                    // above.
                    if (refreshRequested) completedPlaybacks.remove(playbackKey);
                    cached = refreshRequested
                            ? null
                            : takeCompletedPlayback(playbackKey);
                    if (cached != null) {
                        return decodeCurrentPlayback(cached.raw, false, siteHeaders, providerOwner, cached.epoch, arguments.optString(0, ""));
                    }
                    return invokePlayerWithCompatibilityProxy(
                            spider, arguments, providerOwner, playbackKey,
                            refreshRequested, siteHeaders
                    );
                }
            } finally {
                releasePlaybackLock(playbackKey, lock);
            }
        } finally {
            PLAYER_CONTENT_PROXY_LOCK.unlock();
        }
    }

    private Object invokePlayerWithCompatibilityProxy(
            Spider spider,
            JSONArray arguments,
            BridgeProviderOwnerRegistry.Binding providerOwner,
            String playbackKey,
            boolean refreshRequested,
            JSONObject siteHeaders
    ) throws Exception {
        long resolutionEpoch = ProviderMediaEpoch.advance(providerOwner.jarKey);
        Throwable firstError = null;
        // A modern JS player may perform login/settings side effects. Do not
        // replay it as part of the older Java proxy recovery heuristic.
        int attempts = spider instanceof BridgeJavaScriptSpider || spider instanceof com.fongmi.chaquo.Spider ? 1 : 2;
        for (int attempt = 0; attempt < attempts; attempt++) {
            FongMiCompatProxyServer.Lease lease = null;
            try {
                ProviderMediaEpoch.requireCurrent(providerOwner.jarKey, resolutionEpoch);
                if (attempt > 0) {
                    FongMiCompatProxyServer.restart(context);
                    // Any cached raw localhost URL was issued against the old
                    // process-global port. Never wrap it into a fresh session.
                    completedPlaybacks.clear();
                }
                lease = FongMiCompatProxyServer.acquire(
                        context,
                        providerOwner
                );
                String raw = spider.playerContent(
                        arguments.getString(0),
                        arguments.getString(1),
                        stringList(arguments, 2)
                );
                ProviderMediaEpoch.requireCurrent(providerOwner.jarKey, resolutionEpoch);
                FongMiCompatProxyServer.Failure proxyFailure = lease.failure();
                if (proxyFailure != FongMiCompatProxyServer.Failure.NONE
                        && !isPlayableResponse(raw)) {
                    if (attempt + 1 < attempts) {
                        firstError = playbackProxyFailure(proxyFailure, null);
                        continue;
                    }
                    throw playbackProxyFailure(proxyFailure, firstError);
                }
                if (!refreshRequested && isPlayableResponse(raw)) {
                    completedPlaybacks.put(
                            playbackKey,
                            new CachedPlayback(raw == null ? "" : raw, providerOwner.jarKey, resolutionEpoch)
                    );
                }
                // Secure a returned compatibility URL while its exact owner
                // lease is still active. The resulting 9978 media capability
                // permanently retains that owner after this lease closes.
                return decodeCurrentPlayback(raw, refreshRequested, siteHeaders, providerOwner, resolutionEpoch, arguments.optString(0, ""));
            } catch (Throwable error) {
                FongMiCompatProxyServer.Failure proxyFailure = lease == null
                        ? FongMiCompatProxyServer.Failure.NOT_READY
                        : lease.failure();
                if (attempt + 1 < attempts
                        && proxyFailure != FongMiCompatProxyServer.Failure.NONE) {
                    firstError = playbackProxyFailure(proxyFailure, error);
                    continue;
                }
                if (proxyFailure != FongMiCompatProxyServer.Failure.NONE) {
                    throw playbackProxyFailure(proxyFailure, error);
                }
                if (error instanceof Exception) throw (Exception) error;
                if (error instanceof Error) throw (Error) error;
                throw new IllegalStateException("playerContent failed", error);
            } finally {
                if (lease != null) lease.close();
            }
        }
        throw new IllegalStateException(
                "TVBox local proxy recovery failed",
                firstError
        );
    }

    private Object decodeCurrentPlayback(String raw, boolean refreshRequested,
            JSONObject siteHeaders, BridgeProviderOwnerRegistry.Binding owner, long expectedEpoch, String playbackFlag) throws Exception {
        ProviderMediaEpoch.requireCurrent(owner.jarKey, expectedEpoch);
        Object decoded = decodePlaybackResult(raw, refreshRequested, siteHeaders, owner, playbackFlag);
        // An authorization/config action may run while the provider is awaiting
        // user input. Never stamp its old result with that action's new epoch.
        ProviderMediaEpoch.requireCurrent(owner.jarKey, expectedEpoch);
        return decoded;
    }

    private static IllegalStateException playbackProxyFailure(
            FongMiCompatProxyServer.Failure failure,
            Throwable cause
    ) {
        String message = failure == FongMiCompatProxyServer.Failure.NOT_READY
                ? "TVBox 本地代理未就绪"
                : "Spider 内部代理处理失败";
        return cause == null
                ? new IllegalStateException(message)
                : new IllegalStateException(message, cause);
    }

    /**
     * Retains the per-resource lock before waiting on its monitor. Removing a
     * bare monitor as soon as its current owner exits lets a third caller
     * create a different monitor while a second caller is still queued on the
     * old one. The retain count keeps every waiter on the same monitor and
     * still allows unused playback keys to be reclaimed.
     */
    private PlaybackLock retainPlaybackLock(String playbackKey) {
        return playbackLocks.compute(playbackKey, (ignored, existing) -> {
            PlaybackLock retained = existing == null
                    ? new PlaybackLock()
                    : existing;
            retained.retainCount++;
            return retained;
        });
    }

    private void releasePlaybackLock(String playbackKey, PlaybackLock lock) {
        playbackLocks.compute(playbackKey, (ignored, current) -> {
            if (current != lock) return current;
            current.retainCount--;
            return current.retainCount == 0 ? null : current;
        });
    }

    static boolean requestsPlaybackRefresh(JSONObject payload) {
        return payload != null
                && (payload.optBoolean("refreshPlayback", false)
                || payload.optBoolean("bypassPlaybackCache", false)
                || payload.optBoolean("refreshRequested", false));
    }

    private static Object decodePlaybackResult(
            String raw,
            boolean refreshPerformed,
            JSONObject siteHeaders,
            BridgeProviderOwnerRegistry.Binding providerOwner,
            String playbackFlag
    ) {
        return BridgeMediaSessionRegistry.securePlaybackResult(
                decodeRawResult(raw),
                refreshPerformed,
                siteHeaders,
                providerOwner,
                playbackFlag
        );
    }

    /**
     * Only successful handoffs may be replayed. Provider errors such as a
     * missing cloud cookie must never survive a subsequent login attempt.
     */
    static boolean isPlayableResponse(String raw) {
        if (raw == null || raw.trim().isEmpty()) return false;
        try {
            Object value = new JSONTokener(raw).nextValue();
            return isPlayableResult(value);
        } catch (Throwable ignored) {
            return false;
        }
    }

    /** Provider-neutral structural check used by the interaction lifecycle. */
    static boolean isPlayableResult(Object value) {
        if (!(value instanceof JSONObject)) return false;
        JSONObject object = (JSONObject) value;
        if (!providerPlaybackMessage(object).isEmpty()) return false;
        Object url = object.opt("url");
        if (url instanceof String) {
            return !((String) url).trim().isEmpty();
        }
        if (url instanceof JSONArray) {
            JSONArray urls = (JSONArray) url;
            // FongMi UrlAdapter uses alternating quality-name/URL pairs.
            for (int index = 1; index < urls.length(); index += 2) {
                if (!urls.optString(index, "").trim().isEmpty()) return true;
            }
        }
        if (url instanceof JSONObject) {
            JSONObject urlObject = (JSONObject) url;
            JSONArray values = urlObject.optJSONArray("values");
            if (values == null || values.length() == 0) return false;
            // A persisted position can point at an unavailable smart stream
            // while another quality (usually original) is valid.
            for (int index = 0; index < values.length(); index++) {
                JSONObject item = values.optJSONObject(index);
                if (item != null && !item.optString("v", "").trim().isEmpty()) {
                    return true;
                }
            }
        }
        return false;
    }

    /**
     * Returns the provider-authored terminal playback message without
     * interpreting its language or attempting to infer an account provider.
     */
    static String providerPlaybackMessage(Object value) {
        return providerMessage(value);
    }

    /**
     * Returns a provider-authored event message without assigning it UI or
     * outcome semantics. Playback callers may still treat a message-only
     * result as their terminal error; configuration actions expose the same
     * value on the request-owned event channel.
     */
    static String providerMessage(Object value) {
        if (!(value instanceof JSONObject)) return "";
        JSONObject object = (JSONObject) value;
        for (String key : new String[] {"msg", "errMsg", "error"}) {
            Object raw = object.opt(key);
            if (raw == null || raw == JSONObject.NULL) continue;
            String message = String.valueOf(raw).trim();
            if (!message.isEmpty()) return message;
        }
        return "";
    }

    private CachedPlayback takeCompletedPlayback(String key) {
        CachedPlayback cached = completedPlaybacks.remove(key);
        if (cached == null || ProviderMediaEpoch.current(cached.scope) != cached.epoch) return null;
        if (System.currentTimeMillis() - cached.createdAt
                > PLAYBACK_HANDOFF_CACHE_MS) {
            return null;
        }
        return cached;
    }

    private static Object decodeRawResult(String raw) {
        if (raw == null || raw.trim().isEmpty()) return "";
        try {
            return new JSONTokener(raw).nextValue();
        } catch (Throwable ignored) {
            return raw;
        }
    }

    private static final class CachedPlayback {
        final String raw;
        final long createdAt;

        final String scope;
        final long epoch;

        CachedPlayback(String raw, String scope, long epoch) {
            this.scope = scope;
            this.epoch = epoch;
            this.raw = raw;
            this.createdAt = System.currentTimeMillis();
        }
    }

    private static final class PlaybackLock {
        // Access is serialized by ConcurrentHashMap.compute for this key.
        int retainCount;
    }

    private ProviderLifecycle.Lease acquireProviderLease(BridgeProviderOwnerRegistry.Binding owner) throws Exception {
        liveDanmaku.beforeInvoke(owner.configurationID, owner.hosts, owner.networkPolicy, owner.jarKey, false);
        return lifecycle.acquire(owner.jarKey, false);
    }

    Object[] proxy(
            BridgeProviderOwnerRegistry.Binding owner,
            Map<String, String> params
    ) {
        if (owner == null || owner.jarKey.isEmpty()) return null;
        // A proxy call is part of the provider capability that created it.
        // Never guess from the most recently used jar or probe every loaded
        // jar: both approaches can leak credentials/media across sites.
        try (ProviderLifecycle.Lease lease = acquireProviderLease(owner);
             ConfigurationHostPolicy.Lease hosts = hostPolicy.acquire(owner.configurationID, owner.hosts, owner.networkPolicy)) {
            if ("jar".equals(params.get("do")) || "js".equals(params.get("do")) || "py".equals(params.get("do"))) {
                if (!owner.siteKey.equals(params.get("siteKey"))) return null;
                Spider spider = spiders.get(owner.instanceKey);
                try { return spider == null ? null : ProxyResponse.normalize(spider.proxy(params)); }
                catch (Exception error) { throw new IllegalStateException("Spider proxy failed", error); }
            }
            return ProxyResponse.normalize(invokeProxy(proxyMethods.get(owner.jarKey), params));
        } catch (InterruptedException cancelled) {
            Thread.currentThread().interrupt();
            return null;
        } catch (Exception error) {
            throw new IllegalStateException("Provider proxy network operation failed", error);
        }
    }

    JSONObject timeshift(BridgeTimeshiftSessionRegistry.Operation operation) throws Exception {
        BridgeProviderOwnerRegistry.Binding owner = operation.session.owner;
        operation.attachRunner();
        try (ProviderLifecycle.Lease ignored = acquireProviderLease(owner);
             ConfigurationHostPolicy.Lease hosts = hostPolicy.acquire(owner.configurationID, owner.hosts, owner.networkPolicy);
             com.github.catvod.net.Net network = new com.github.catvod.net.Net(
                     cookieStores.get(owner.instanceKey))) {
            operation.attach(network);
            PLAYER_CONTENT_PROXY_LOCK.lockInterruptibly();
            try {
                operation.requireCurrent();
                String endpoint = operation.endpoint();
                java.net.URI proxy = BridgeServer.providerProxyURI(endpoint);
                if (proxy != null) {
                    // Do not publish a process-global compatibility lease for a
                    // seek. Dispatch to its captured owner on this worker, so a
                    // cancelled callback cannot outlive the serialization lock
                    // and accidentally borrow a later provider's active lease.
                    Map<String, String> parameters = new java.util.LinkedHashMap<>(BridgeServer.parseQuery(endpoint));
                    String cookie = network.getCookie(endpoint);
                    if (!cookie.isEmpty()) parameters.put("cookie", cookie);
                    parameters.put("user-agent", System.getProperty("http.agent", "OKVideoMac"));
                    parameters.put("host", proxy.getRawAuthority());
                    Object[] response = proxy(owner, parameters);
                    if (response == null || response.length < 3 || !(response[2] instanceof java.io.InputStream)) {
                        throw new java.io.IOException("Invalid timeshift proxy response");
                    }
                    try (java.io.InputStream body = (java.io.InputStream) response[2]) {
                        operation.requireCurrent();
                        if (!(response[0] instanceof Integer) || (Integer) response[0] < 200 || (Integer) response[0] >= 300) {
                            throw new java.io.IOException("Timeshift endpoint failed");
                        }
                        if (response.length > 3 && response[3] instanceof Map) {
                            for (Map.Entry<?, ?> header : ((Map<?, ?>) response[3]).entrySet()) {
                                if ("set-cookie".equalsIgnoreCase(String.valueOf(header.getKey()))) {
                                    network.setCookie(endpoint, String.valueOf(header.getValue()));
                                }
                            }
                        }
                        return readTimeshiftResult(body, operation);
                    }
                }
                var pending = network.requestStreamAsync(endpoint, com.github.catvod.net.NetOptions.from(
                        "{\"timeout\":15000,\"callTimeout\":15000,\"cookie\":true}"));
                try (com.github.catvod.net.Net.StreamResult response = pending.get()) {
                    if (response.code < 200 || response.code >= 300) throw new java.io.IOException("Timeshift endpoint failed");
                    return readTimeshiftResult(response, operation);
                } finally { pending.cancel(true); }
            } finally { PLAYER_CONTENT_PROXY_LOCK.unlock(); }
        } finally { operation.detach(); }
    }

    private JSONObject readTimeshiftResult(java.io.InputStream response,
            BridgeTimeshiftSessionRegistry.Operation operation) throws Exception {
        java.io.ByteArrayOutputStream bytes = new java.io.ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        int count;
        while ((count = response.read(buffer)) != -1) {
            operation.requireCurrent();
            if (bytes.size() + count > BridgeTimeshiftSessionRegistry.MAX_BYTES) {
                throw new java.io.IOException("Timeshift response exceeds 2 MiB");
            }
            bytes.write(buffer, 0, count);
        }
        operation.requireCurrent();
        JSONObject result = new JSONObject(bytes.toString(java.nio.charset.StandardCharsets.UTF_8.name()));
        if (!isPlayableResult(result) || result.optInt("parse", 0) != 0 || result.optInt("jx", 0) != 0) {
            throw new java.io.IOException("Timeshift endpoint did not return direct media");
        }
        if (!(result.opt("url") instanceof String)) throw new java.io.IOException("Invalid timeshift media URL");
        result.put("url", result.optString("playUrl", "") + result.getString("url"));
        result.remove("playUrl");
        // Upstream applies only URL, headers and format from a seek reply;
        // the original control session and timeline remain.
        result.remove("timeshift");
        operation.requireCurrent();
        JSONObject secured = (JSONObject) BridgeMediaSessionRegistry.securePlaybackResult(result, false, null, operation.session.owner);
        operation.requireCurrent();
        return secured;
    }

    private Spider spider(JSONObject payload) throws Exception {
        String siteKey = requireString(payload, "siteKey");
        String key = spiderKey(payload, siteKey);
        Spider existing = spiders.get(key);
        if (existing != null) {
            return existing;
        }
        Object lock = spiderLocks.computeIfAbsent(key, ignored -> new Object());
        synchronized (lock) {
            existing = spiders.get(key);
            if (existing != null) {
                return existing;
            }
            Spider created = createSpider(payload, siteKey);
            spiders.put(key, created);
            return created;
        }
    }

    private final ConcurrentHashMap<String, ReentrantLock> detailRecoveryLocks = new ConcurrentHashMap<>();

    private String recoverNavigationDetail(JSONObject payload, List<String> ids) throws Exception {
        String site = requireString(payload, "siteKey");
        String key = spiderKey(payload, site);
        ReentrantLock lock = detailRecoveryLocks.computeIfAbsent(key, ignored -> new ReentrantLock());
        lock.lockInterruptibly();
        try {
            // Read AFTER acquiring the gate: a preceding request may already
            // have repaired this source. Waiters must not reset its new instance.
            Spider current = spider(payload);
            return ProviderDetailRecovery.load(() -> current.detailContent(ids),
                    () -> current.homeContent(true), () -> {
                        if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                        Spider replacement = createSpider(payload, site);
                        if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                        spiders.replace(key, current, replacement);
                        // Do not call destroy(), reload the JAR or advance the
                        // media epoch: these providers share login/proxy state.
                        return replacement.detailContent(ids);
                    });
        } finally { lock.unlock(); }
    }

    private Spider createSpider(JSONObject payload, String siteKey) throws Exception {
        String key = spiderKey(payload, siteKey);
        String api = requireString(payload, "api");
        if (!payload.has("javaScript") && !payload.has("python") && !api.startsWith("csp_")) {
            throw new IllegalArgumentException("Only csp_ Java/Dex APIs are allowed");
        }
        if (payload.has("javaScript") && payload.has("python")) throw new IllegalArgumentException("Only one script runtime may be selected");
        String jarKey = jarKey(payload);
        Spider created;
        if (payload.has("python")) {
            BridgePythonDescriptor descriptor = new BridgePythonDescriptor(payload.getJSONObject("python"));
            BridgePythonSources sources = new BridgePythonSources(descriptor, httpClient, siteCookies(key));
            String configurationID = requireString(payload, "configurationID");
            created = new com.fongmi.chaquo.Loader().spider(descriptor.rootURL, siteKey, key, siteCookies(key),
                    () -> BridgeConfigurationWebView.userAgent(context), sources, () -> {
                        BridgeActionActivity activity = BridgeActionActivity.currentActivity();
                        String interaction = activity == null ? "" : activity.ownedInteractionID();
                        BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.binding(interaction);
                        if (owner == null || !owner.configurationID.equals(configurationID)
                                || !owner.jarKey.equals(jarKey) || !owner.siteKey.equals(siteKey) || !owner.instanceKey.equals(key)
                                || !BridgeInteractionRegistry.ownsLatest(interaction) || BridgeInteractionRegistry.terminal(interaction)) {
                            throw new IllegalStateException("Python dialog requires an active interaction for this provider");
                        }
                    });
        } else if (payload.has("javaScript")) {
            BridgeJavaScriptDescriptor descriptor = new BridgeJavaScriptDescriptor(payload.getJSONObject("javaScript"));
            DexClassLoader functions = payload.optString("jarURL", "").isEmpty() ? null : loader(payload, jarKey);
            BridgeJavaScriptModule modules = new BridgeJavaScriptModule(descriptor, httpClient);
            created = new BridgeJavaScriptSpider(descriptor, functions, modules, siteCookies(key),
                    key, requireString(payload, "configurationID"), jarKey, siteKey);
        } else {
            DexClassLoader loader = loader(payload, jarKey);
            Object value = SpiderClassResolver.instantiate(loader, api);
            if (!(value instanceof Spider)) {
                throw new IllegalStateException("DEX class is not a CatVod Spider");
            }
            created = (Spider) value;
        }
        created.siteKey = siteKey;
        if (!(created instanceof com.fongmi.chaquo.Spider)) created.net = new com.github.catvod.net.Net(siteCookies(key), key);
        created.local = new com.github.catvod.utils.Local(key);
        // Match upstream JarLoader: Spider.init receives Application, while
        // UI interactions obtain their owned Activity through the runtime.
        try { created.init(payload.has("javaScript") || payload.has("python") ? context
                : BridgeApplication.pluginContext(context), payload.optString("ext", "")); }
        catch (Exception | Error error) {
            try { created.close(); } catch (Throwable cleanup) { error.addSuppressed(cleanup); }
            try { created.destroy(); } catch (Throwable cleanup) { error.addSuppressed(cleanup); }
            throw error;
        }
        return created;
    }

    private BridgeSiteCookies siteCookies(String key) {
        return cookieStores.computeIfAbsent(key, scope -> new BridgeSiteCookies(context, scope));
    }

    BridgeSiteCookies webCookies(BridgeProviderOwnerRegistry.Binding owner) {
        if (owner == null || !owner.sameOwner(BridgeProviderOwnerRegistry.binding(owner.interactionID))
                || !BridgeInteractionRegistry.ownsLatest(owner.interactionID)
                || BridgeInteractionRegistry.terminal(owner.interactionID)) {
            throw new IllegalStateException("Provider web interaction expired");
        }
        return siteCookies(owner.instanceKey);
    }

    private DexClassLoader loader(JSONObject payload, String key) throws Exception {
        DexClassLoader existing = loaders.get(key);
        if (existing != null) return existing;
        Object lock = loaderLocks.computeIfAbsent(key, ignored -> new Object());
        synchronized (lock) {
            existing = loaders.get(key);
            if (existing != null) return existing;
            String jarURL = requireString(payload, "jarURL");
            String jarMD5 = payload.optString("jarMD5", "")
                    .trim()
                    .toLowerCase(Locale.ROOT);
            File jar = downloadJar(jarURL, jarMD5);
            File optimized = new File(context.getCodeCacheDir(), "dex");
            if (!optimized.exists() && !optimized.mkdirs()) {
                throw new IllegalStateException("Unable to create DEX cache");
            }
            DexClassLoader created = new DexClassLoader(
                    jar.getAbsolutePath(),
                    optimized.getAbsolutePath(),
                    optimized.getAbsolutePath(),
                    com.github.catvod.utils.RuntimeModule.getSpiderClassLoader()
            );
            invokePackageInit(created);
            registerProxy(key, created);
            loaders.put(key, created);
            return created;
        }
    }

    private void registerProxy(String key, DexClassLoader loader) {
        try {
            Class<?> type = loader.loadClass("com.github.catvod.spider.Proxy");
            proxyMethods.put(key, type.getMethod("proxy", Map.class));
        } catch (Throwable ignored) {
            proxyMethods.remove(key);
        }
    }

    private static Object[] invokeProxy(Method method, Map<String, String> params) {
        if (method == null) throw new BridgeProxyFailure("proxyNotRegistered");
        final Object value;
        try {
            value = method.invoke(null, params);
        } catch (Throwable error) {
            throw new BridgeProxyFailure("jarInvocation", error);
        }
        if (value == null) throw new BridgeProxyFailure("nullResponse");
        if (!(value instanceof Object[])) throw new BridgeProxyFailure("invalidReturnType");
        return (Object[]) value;
    }

    private File downloadJar(String rawURL, String expectedMD5) throws Exception {
        String jarURL = rawURL;
        int marker = rawURL.indexOf(";md5;");
        if (marker >= 0) {
            jarURL = rawURL.substring(0, marker);
            if (expectedMD5.isEmpty()) {
                expectedMD5 = rawURL.substring(marker + 5).trim().toLowerCase(Locale.ROOT);
            }
        }
        if (!jarURL.startsWith("https://") && !jarURL.startsWith("http://")) {
            throw new IllegalArgumentException("DEX package must use HTTP/HTTPS");
        }
        return jarCache.load(jarURL, expectedMD5, (url, output) -> {
            Request request = new Request.Builder().url(url).get().build();
            try (Response response = httpClient.newCall(request).execute()) {
                if (!response.isSuccessful() || response.body() == null) {
                    throw new IllegalStateException(
                            "DEX download HTTP " + response.code()
                    );
                }
                try (InputStream input = response.body().byteStream()) {
                    byte[] buffer = new byte[16_384];
                    int count;
                    while ((count = input.read(buffer)) != -1) {
                        output.write(buffer, 0, count);
                    }
                }
            }
        });
    }

    private void invokePackageInit(DexClassLoader loader) throws Exception {
        Class<?> type;
        try { type = loader.loadClass("com.github.catvod.spider.Init"); }
        catch (ClassNotFoundException absent) { return; }
        Method method = type.getMethod("init", Context.class);
        // FongMi bootstraps packages with Application. Only an absent Init is
        // optional; exceptions thrown by an existing initializer propagate.
        ProviderReflection.invoke(method, null, BridgeApplication.pluginContext(context));
    }

    private static String jarKey(JSONObject payload) {
        String md5 = payload.optString("jarMD5", "").trim();
        String artifact = md5.isEmpty()
                ? payload.optString("jarURL", "").trim()
                : md5.toLowerCase(Locale.ROOT);
        if (payload.has("javaScript")) {
            try {
                BridgeJavaScriptDescriptor descriptor = new BridgeJavaScriptDescriptor(payload.getJSONObject("javaScript"));
                artifact = "js:" + descriptor.identity + "|functions:" + artifact;
            } catch (Exception error) {
                throw new IllegalArgumentException("Invalid JavaScript source descriptor", error);
            }
        }
        if (payload.has("python")) {
            if (payload.has("javaScript")) throw new IllegalArgumentException("Only one script runtime may be selected");
            try {
                BridgePythonDescriptor descriptor = new BridgePythonDescriptor(payload.getJSONObject("python"));
                artifact = "py:" + descriptor.identity;
            } catch (Exception error) {
                throw new IllegalArgumentException("Invalid Python source descriptor", error);
            }
        }
        return payload.optString("configurationID", "").trim() + "|" + artifact;
    }

    static String spiderKey(JSONObject payload, String siteKey) {
        String[] inputs = new String[] {
                payload.optString("configurationID", "").trim(), siteKey,
                payload.optString("api", ""), payload.optString("ext", ""),
                payload.optString("jarURL", ""), jarKey(payload),
                payload.optJSONArray("hosts") == null ? "[]" : payload.optJSONArray("hosts").toString() };
        ConfigurationNetworkPolicy network = ConfigurationNetworkPolicy.fromRequest(payload);
        if (network.empty) return ProviderInstanceIdentity.key(inputs);
        String[] scoped = java.util.Arrays.copyOf(inputs, inputs.length + 1);
        scoped[inputs.length] = network.identity;
        return ProviderInstanceIdentity.key(scoped);
    }

    private static String requireString(JSONObject object, String key) {
        String value = object.optString(key, "").trim();
        if (value.isEmpty()) throw new IllegalArgumentException("Missing " + key);
        return value;
    }

    private static HashMap<String, String> stringMap(JSONObject object) {
        HashMap<String, String> values = new HashMap<>();
        if (object == null) return values;
        for (java.util.Iterator<String> keys = object.keys(); keys.hasNext(); ) {
            String key = keys.next();
            values.put(key, object.optString(key, ""));
        }
        return values;
    }

    private static List<String> stringList(JSONArray arguments, int index) {
        ArrayList<String> values = new ArrayList<>();
        Object value = arguments.opt(index);
        if (value instanceof JSONArray) {
            JSONArray array = (JSONArray) value;
            for (int item = 0; item < array.length(); item++) {
                values.add(array.optString(item, ""));
            }
        } else if (value != null && value != JSONObject.NULL) {
            values.add(String.valueOf(value));
        }
        return values;
    }

}
