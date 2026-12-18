package com.okvideomac.dexbridge;

import android.os.Handler;
import android.os.Looper;
import android.webkit.CookieManager;
import android.webkit.WebView;
import androidx.webkit.CookieManagerCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import okhttp3.Cookie;
import okhttp3.HttpUrl;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/** One provider's browser profile and its Net jar. All browser work is on main. */
final class BridgeWebProfile implements AutoCloseable {
    final CookieManager manager;
    private final BridgeSiteCookies store;
    private final BooleanSupplier owns;
    private final Consumer<String> failure;
    private final Runnable synchronizedCookies;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final LinkedHashSet<String> pinned = new LinkedHashSet<>();
    private final LinkedHashSet<String> observed = new LinkedHashSet<>();
    private final Runnable tick = this::pump;
    private BridgeSiteCookies.Observation observation;
    private BridgeSiteCookies.Snapshot applied;
    private Runnable ready;
    private boolean busy, closing;
    private volatile boolean closed;
    private long importGeneration;

    /** Call immediately after new WebView, before settings or navigation. */
    BridgeWebProfile(WebView web, BridgeSiteCookies store, BridgeProviderWebRequest options,
                     BooleanSupplier owns, Runnable synchronizedCookies, Consumer<String> failure) {
        requireMain();
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
                || !WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) {
            throw new IllegalStateException("Update Android System WebView to use isolated provider login");
        }
        this.store = store; this.owns = owns; this.synchronizedCookies = synchronizedCookies; this.failure = failure;
        WebViewCompat.setProfile(web, store.browserProfileName);
        manager = WebViewCompat.getProfile(web).getCookieManager();
        manager.setAcceptThirdPartyCookies(web, true);
        pinned.add(cookieURL(options.url));
        for (BridgeProviderWebRequest.Group group : options.groups) pinned.add(cookieURL(group.url));
    }

    void start(Runnable ready) {
        requireMain();
        if (!current() || observation != null) return;
        this.ready = ready;
        observation = store.observe(snapshot -> main.post(this::pump));
        busy = true;
        watchImport();
        // Net's persisted jar is authoritative on open. Clear only this exact
        // provider profile; no global CookieManager or browser data is touched.
        manager.removeAllCookies(ignored -> {
            if (!current()) return;
            apply(observation.initial, true);
        });
    }

    /** Resource callbacks may run off-main; keep both URL storage and work bounded. */
    synchronized void observeURL(String value) {
        if (closed || !BridgeProviderWebRequest.validURL(value)) return;
        String url = cookieURL(value);
        if (pinned.contains(url)) return;
        observed.remove(url); observed.add(url);
        while (pinned.size() + observed.size() > 128) observed.remove(observed.iterator().next());
    }

    private void pump() {
        requireMain();
        main.removeCallbacks(tick);
        if (!current()) { close(); return; }
        if (busy) return;
        BridgeSiteCookies.Snapshot latest = store.snapshot();
        if (applied == null || applied.revision != latest.revision) { apply(latest, false); return; }
        if (ready != null) {
            Runnable callback = ready; ready = null;
            callback.run();
        } else syncNow();
        if (current()) main.postDelayed(tick, 1000);
    }

    private void apply(BridgeSiteCookies.Snapshot latest, boolean initial) {
        if (!current()) return;
        busy = true;
        watchImport();
        Map<String, Cookie> before = index(initial || applied == null ? List.of() : applied.cookies);
        Map<String, Cookie> after = index(latest.cookies);
        List<Write> writes = new ArrayList<>();
        for (Map.Entry<String, Cookie> entry : before.entrySet()) if (!after.containsKey(entry.getKey())) {
            Cookie cookie = entry.getValue();
            writes.add(new Write(cookie, cookie.newBuilder().value("").expiresAt(0).build().toString()));
        }
        for (Map.Entry<String, Cookie> entry : after.entrySet()) if (!entry.getValue().equals(before.get(entry.getKey()))) {
            writes.add(new Write(entry.getValue(), entry.getValue().toString()));
        }
        Runnable done = () -> {
            if (!current()) return;
            applied = latest; busy = false;
            main.post(this::pump);
        };
        if (writes.isEmpty()) { done.run(); return; }
        AtomicInteger remaining = new AtomicInteger(writes.size());
        for (Write write : writes) manager.setCookie(write.url, write.value, accepted -> {
            if (!current()) return;
            if (!accepted) { fail("WebView rejected a provider cookie"); return; }
            if (remaining.decrementAndGet() == 0) done.run();
        });
    }

    /** False means a native mutation/import is pending, never login success. */
    boolean syncNow() {
        requireMain();
        if (!current() || busy || ready != null || applied == null) return false;
        BridgeSiteCookies.Snapshot before = store.snapshot();
        if (before.revision != applied.revision) { main.post(this::pump); return false; }
        Map<String, List<String>> records = new LinkedHashMap<>();
        try {
            List<String> urls;
            synchronized (this) { urls = new ArrayList<>(pinned); urls.addAll(observed); }
            for (String url : urls) records.put(url, CookieManagerCompat.getCookieInfo(manager, url));
            BridgeSiteCookies.SyncResult result;
            // Capture the resulting revision atomically; a later native write
            // must still be delivered to the browser, never swallowed here.
            synchronized (store) {
                result = store.syncFromWeb(records, before);
                if (result == BridgeSiteCookies.SyncResult.SYNCED) applied = store.snapshot();
            }
            if (result == BridgeSiteCookies.SyncResult.STALE) { main.post(this::pump); return false; }
            if (result != BridgeSiteCookies.SyncResult.SYNCED) { fail("Provider cookies could not be saved (" + result + ")"); return false; }
            manager.flush();
            if (!closing && current()) synchronizedCookies.run();
            return true;
        } catch (RuntimeException error) { fail("Provider cookie synchronization failed"); return false; }
    }

    private boolean current() { return !closed && owns.getAsBoolean(); }

    private void watchImport() {
        long generation = ++importGeneration;
        main.postDelayed(() -> {
            if (current() && busy && generation == importGeneration) fail("Provider cookie import timed out");
        }, 10000);
    }

    private void fail(String message) {
        if (closed) return;
        closed = true; main.removeCallbacksAndMessages(null);
        if (observation != null) observation.close();
        if (owns.getAsBoolean()) failure.accept(message);
    }

    @Override public void close() {
        requireMain();
        if (closed || closing) return;
        closing = true;
        // Save the final visible cookies on manual dismissal. An expired owner
        // or pending native mutation can never import a stale browser snapshot.
        syncNow();
        closed = true; main.removeCallbacksAndMessages(null);
        if (observation != null) observation.close();
        ready = null;
    }

    private static Map<String, Cookie> index(List<Cookie> cookies) {
        Map<String, Cookie> result = new LinkedHashMap<>();
        for (Cookie cookie : cookies) if (!BridgeConfigurationProxy.COOKIE.equals(cookie.name())) {
            result.put(cookie.domain() + "\n" + cookie.path() + "\n" + cookie.name(), cookie);
        }
        return result;
    }

    private static String cookieURL(String value) {
        HttpUrl url = HttpUrl.get(value);
        return url.newBuilder().query(null).fragment(null).build().toString();
    }

    private static void requireMain() {
        if (Looper.myLooper() != Looper.getMainLooper()) throw new IllegalStateException("Web profile requires the main thread");
    }

    private static final class Write {
        final String url, value;
        Write(Cookie cookie, String value) {
            url = new HttpUrl.Builder().scheme(cookie.secure() ? "https" : "http")
                    .host(cookie.domain()).encodedPath(cookie.path()).build().toString();
            this.value = value;
        }
    }
}
