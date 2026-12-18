package com.okvideomac.dexbridge;

import android.content.Context;
import android.content.SharedPreferences;
import com.github.catvod.net.Net;
import com.github.catvod.utils.HostStorageKey;
import com.google.gson.Gson;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Collections;
import java.util.Locale;
import java.util.function.Consumer;
import java.util.stream.Collectors;
import okhttp3.Cookie;
import okhttp3.HttpUrl;

/** A cookie jar owned by one configuration, artifact and site, never by the process. */
final class BridgeSiteCookies implements Net.Cookies {
    private static final int MAX_COOKIES = 1024;
    private final SharedPreferences preferences;
    private final LinkedHashMap<String, Cookie> cookies = new LinkedHashMap<>();
    private final Gson gson = new Gson();
    final String browserProfileName;
    private long revision;
    private Observation observation;

    BridgeSiteCookies(Context context, String scope) {
        if (scope == null || scope.isEmpty()) throw new IllegalArgumentException("Cookie scope is required");
        browserProfileName = "okvideo-site-" + HostStorageKey.sha256(scope);
        preferences = context.getSharedPreferences("spider_cookies_" + HostStorageKey.sha256(scope), Context.MODE_PRIVATE);
        try {
            StoredCookie[] stored = gson.fromJson(preferences.getString("persistent", "[]"), StoredCookie[].class);
            if (stored != null) for (StoredCookie entry : stored) {
                try {
                    Cookie cookie = entry.cookie();
                    if (cookie.expiresAt() > System.currentTimeMillis() && cookies.size() < MAX_COOKIES) cookies.put(key(cookie), cookie);
                } catch (RuntimeException ignored) { /* Discard an invalid individual record. */ }
            }
        } catch (RuntimeException ignored) { /* A damaged cache must not prevent source initialization. */ }
    }

    @Override public synchronized String getCookie(String url) {
        HttpUrl target = url == null ? null : HttpUrl.parse(url);
        if (target == null) return "";
        removeExpired();
        return cookies.values().stream().filter(cookie -> cookie.matches(target))
                .sorted(Comparator.comparingInt((Cookie cookie) -> cookie.path().length()).reversed())
                .map(cookie -> cookie.name() + "=" + cookie.value()).collect(Collectors.joining("; "));
    }

    @Override public synchronized boolean setCookie(String url, String value) {
        HttpUrl target = url == null ? null : HttpUrl.parse(url);
        if (target == null || value == null || value.length() > 4096) return false;
        Cookie cookie = Cookie.parse(target, value);
        if (cookie == null || BridgeConfigurationProxy.COOKIE.equals(cookie.name())) return false;
        LinkedHashMap<String, Cookie> previous = new LinkedHashMap<>(cookies);
        long previousRevision = revision;
        removeExpired();
        String key = key(cookie);
        if (cookie.expiresAt() <= System.currentTimeMillis()) cookies.remove(key);
        else cookies.put(key, cookie);
        while (cookies.size() > MAX_COOKIES) cookies.remove(cookies.keySet().iterator().next());
        // Report storage failure to the runtime instead of claiming a login was saved.
        if (persist()) {
            if (!cookies.equals(previous)) {
                revision++;
                if (observation != null) observation.changed.accept(snapshot());
            }
            return true;
        }
        cookies.clear();
        cookies.putAll(previous);
        revision = previousRevision;
        return false;
    }

    private boolean persist() {
        List<StoredCookie> persistent = new ArrayList<>();
        for (Cookie item : cookies.values()) if (item.persistent()) persistent.add(new StoredCookie(item));
        return preferences.edit().putString("persistent", gson.toJson(persistent)).commit();
    }

    synchronized Snapshot snapshot() {
        removeExpired();
        return new Snapshot(this, revision, new ArrayList<>(cookies.values()));
    }

    /** The browser observes explicit Net mutations, not its own synchronization. */
    synchronized Observation observe(Consumer<Snapshot> changed) {
        observation = new Observation(changed, snapshot());
        return observation;
    }

    enum SyncResult { SYNCED, STALE, INVALID, STORAGE_FAILED }

    /**
     * Replaces only cookies visible at the observed URLs. A missing browser
     * cookie means deletion, while other domains and paths remain untouched.
     * A concurrent Net mutation invalidates the captured snapshot, preventing
     * an older browser read from resurrecting an explicitly removed cookie.
     */
    synchronized SyncResult syncFromWeb(Map<String, List<String>> records, Snapshot initial) {
        if (initial == null || initial.owner != this || records == null || records.size() > 128) return SyncResult.INVALID;
        if (initial.revision != revision) return SyncResult.STALE;
        LinkedHashMap<String, Cookie> replacement = new LinkedHashMap<>(cookies);
        long now = System.currentTimeMillis();
        replacement.values().removeIf(cookie -> cookie.expiresAt() <= now);
        int count = 0, size = 0;
        try {
            for (Map.Entry<String, List<String>> entry : records.entrySet()) {
                if (entry.getKey() == null) return SyncResult.INVALID;
                HttpUrl url = HttpUrl.parse(entry.getKey());
                if (url == null || entry.getValue() == null) return SyncResult.INVALID;
                List<Cookie> incoming = new ArrayList<>();
                for (String record : entry.getValue()) {
                    if (record == null || record.length() > 4096 || ++count > 4096
                            || (size += record.length()) > 4 * 1024 * 1024) return SyncResult.INVALID;
                    Cookie cookie = canonicalWebCookie(url, record);
                    if (cookie != null && cookie.expiresAt() > now) incoming.add(cookie);
                }
                replacement.values().removeIf(cookie -> cookie.matches(url));
                for (Cookie cookie : incoming) replacement.put(key(cookie), cookie);
            }
        } catch (IllegalArgumentException error) { return SyncResult.INVALID; }
        while (replacement.size() > MAX_COOKIES) replacement.remove(replacement.keySet().iterator().next());
        if (cookies.equals(replacement)) return SyncResult.SYNCED;
        LinkedHashMap<String, Cookie> previous = new LinkedHashMap<>(cookies);
        cookies.clear(); cookies.putAll(replacement);
        if (!persist()) {
            cookies.clear(); cookies.putAll(previous);
            return SyncResult.STORAGE_FAILED;
        }
        revision++;
        return SyncResult.SYNCED;
    }

    private static Cookie canonicalWebCookie(HttpUrl url, String record) {
        String domain = null;
        String[] attributes = record.split(";", -1);
        for (int i = 1; i < attributes.length; i++) {
            String attribute = attributes[i].trim();
            int equals = attribute.indexOf('=');
            String name = (equals < 0 ? attribute : attribute.substring(0, equals)).trim().toLowerCase(Locale.ROOT);
            // OkHttp's jar has no top-level-site partition key. Never turn a
            // browser-partitioned credential into an unpartitioned one.
            if (name.equals("partitioned")) return null;
            if (name.equals("domain") && equals >= 0) domain = attribute.substring(equals + 1).trim();
        }
        Cookie cookie = Cookie.parse(url, record);
        if (cookie == null) throw new IllegalArgumentException("Invalid browser cookie");
        if (BridgeConfigurationProxy.COOKIE.equals(cookie.name())) return null;
        // Chromium exports domain=host even for a host-only cookie; domain
        // cookies are canonicalized with a leading dot. Ordinary Set-Cookie
        // parsing would incorrectly grant this cookie to subdomains.
        if (domain != null && !domain.startsWith(".")) {
            cookie = cookie.newBuilder().hostOnlyDomain(cookie.domain()).build();
        }
        if (!cookie.matches(url) && cookie.expiresAt() > System.currentTimeMillis()) {
            throw new IllegalArgumentException("Browser cookie is outside the observed URL");
        }
        return cookie;
    }

    static final class Snapshot {
        private final BridgeSiteCookies owner;
        final long revision;
        final List<Cookie> cookies;
        private Snapshot(BridgeSiteCookies owner, long revision, List<Cookie> cookies) {
            this.owner = owner; this.revision = revision;
            this.cookies = Collections.unmodifiableList(cookies);
        }
    }

    final class Observation implements AutoCloseable {
        final Snapshot initial;
        private final Consumer<Snapshot> changed;
        private Observation(Consumer<Snapshot> changed, Snapshot initial) {
            this.changed = java.util.Objects.requireNonNull(changed); this.initial = initial;
        }
        @Override public void close() {
            synchronized (BridgeSiteCookies.this) {
                if (observation == this) observation = null;
            }
        }
    }

    private void removeExpired() {
        long now = System.currentTimeMillis();
        if (cookies.values().removeIf(cookie -> cookie.expiresAt() <= now)) revision++;
    }

    private static String key(Cookie cookie) {
        return cookie.domain() + "\n" + cookie.path() + "\n" + cookie.name();
    }

    private static final class StoredCookie {
        String name, value, domain, path, sameSite;
        long expiresAt;
        boolean hostOnly, secure, httpOnly;

        StoredCookie(Cookie cookie) {
            name = cookie.name(); value = cookie.value(); domain = cookie.domain(); path = cookie.path();
            expiresAt = cookie.expiresAt(); hostOnly = cookie.hostOnly(); secure = cookie.secure(); httpOnly = cookie.httpOnly();
            sameSite = cookie.sameSite();
        }

        Cookie cookie() {
            Cookie.Builder builder = new Cookie.Builder().name(name).value(value).path(path).expiresAt(expiresAt);
            if (hostOnly) builder.hostOnlyDomain(domain); else builder.domain(domain);
            if (secure) builder.secure();
            if (httpOnly) builder.httpOnly();
            if (sameSite != null) builder.sameSite(sameSite);
            return builder.build();
        }
    }
}
