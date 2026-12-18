package com.okvideomac.dexbridge;

import android.net.Uri;
import android.os.SystemClock;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.ArrayDeque;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/** One foreground player subscription. The worker owns and releases all
 * runtime/DNS leases on the same thread, including asynchronous source work. */
final class LiveDanmakuRegistry {
    interface Run { void run(Entry entry) throws Exception; }
    private Entry active;
    private final LinkedHashSet<String> closedTokens = new LinkedHashSet<>();
    private final long idleMillis;
    LiveDanmakuRegistry() { this(60_000); }
    LiveDanmakuRegistry(long idleMillis) { this.idleMillis = idleMillis; }

    static String sourceID(String value, String expectedSite) {
        Uri uri = Uri.parse(value);
        List<String> ids = uri.getPathSegments();
        if (!"spider".equalsIgnoreCase(uri.getScheme()) || uri.getAuthority() == null
                || !uri.getAuthority().equals(expectedSite) || expectedSite.isEmpty()
                || ids.size() != 1 || ids.get(0).isEmpty()
                || uri.getQuery() != null || uri.getFragment() != null)
            throw new IllegalArgumentException("Invalid live danmaku source");
        return ids.get(0);
    }

    JSONObject open(String token, BridgeProviderOwnerRegistry.Binding owner, Run run) throws Exception {
        checkToken(token);
        Entry previous;
        synchronized (this) { previous = active; }
        if (previous != null) stopAndWait(previous);
        final Entry entry;
        synchronized (this) {
            if (closedTokens.contains(token)) throw new IllegalStateException("Danmaku subscription was cancelled");
            if (active != previous) throw new IllegalStateException("Danmaku subscription changed; retry");
            if (previous != null) rememberClosed(previous.token);
            entry = new Entry(token, owner, idleMillis);
            active = entry;
            Thread worker = new Thread(() -> {
                try { if (!entry.stopped) run.run(entry); }
                catch (Throwable error) { entry.fail(error); }
                finally { entry.finished.countDown(); }
            }, "OKVideo-live-danmaku");
            worker.setDaemon(true);
            worker.start();
        }
        return new JSONObject().put("subscription", token);
    }

    JSONObject poll(String token, BridgeProviderOwnerRegistry.Binding owner) throws Exception {
        Entry entry = owned(token, owner);
        if (entry == null) throw new IllegalStateException("Danmaku subscription expired");
        return entry.poll();
    }

    void close(String token, BridgeProviderOwnerRegistry.Binding owner) throws Exception {
        checkToken(token);
        Entry entry = owned(token, owner);
        synchronized (this) { rememberClosed(token); }
        if (entry != null) stopAndWait(entry);
    }

    /** Must run before taking the ordinary RPC DNS or destroy lease. */
    void beforeInvoke(String configurationID, List<String> hosts, String jarKey, boolean reset) throws Exception {
        beforeInvoke(configurationID, hosts, ConfigurationNetworkPolicy.SYSTEM, jarKey, reset);
    }

    void beforeInvoke(String configurationID, List<String> hosts, ConfigurationNetworkPolicy network, String jarKey, boolean reset) throws Exception {
        Entry entry;
        synchronized (this) { entry = active; }
        if (entry != null && (!entry.owner.configurationID.equals(configurationID)
                || !entry.owner.hosts.equals(hosts) || !entry.owner.networkPolicy.equals(network)
                || (reset && entry.owner.jarKey.equals(jarKey)))) {
            stopAndWait(entry);
        }
    }

    private synchronized Entry owned(String token, BridgeProviderOwnerRegistry.Binding owner) {
        if (active == null || !active.token.equals(token)) return null;
        if (!active.owner.sameOwner(owner)) throw new IllegalStateException("Danmaku subscription owner mismatch");
        return active;
    }

    private void stopAndWait(Entry entry) throws Exception {
        entry.cancel();
        // Never replace DNS or destroy a provider whose stop function is still
        // running. A broken provider fails the new operation instead.
        if (!entry.finished.await(5, TimeUnit.SECONDS))
            throw new IllegalStateException("Danmaku provider is still closing; retry");
    }

    private void rememberClosed(String token) {
        closedTokens.add(token);
        while (closedTokens.size() > 128) closedTokens.remove(closedTokens.iterator().next());
    }
    private static void checkToken(String token) {
        if (token == null || !token.matches("[0-9a-fA-F-]{36}"))
            throw new IllegalArgumentException("Invalid danmaku subscription token");
    }

    static final class Entry {
        final String token;
        final BridgeProviderOwnerRegistry.Binding owner;
        final CountDownLatch finished = new CountDownLatch(1);
        private final ArrayDeque<String> queue = new ArrayDeque<>();
        private final long idleMillis;
        private long lastPoll = SystemClock.elapsedRealtime();
        private int bytes;
        private volatile boolean stopped;
        Entry(String token, BridgeProviderOwnerRegistry.Binding owner, long idleMillis) {
            this.token = token; this.owner = owner; this.idleMillis = idleMillis;
        }

        void subscribe(Subscription factory) throws Exception {
            if (stopped) return;
            AutoCloseable subscription = factory.open(this::emit);
            if (subscription == null) throw new IllegalStateException("danmaku must return a subscription");
            try {
                synchronized (this) {
                    while (!stopped) {
                        long remaining = idleMillis - (SystemClock.elapsedRealtime() - lastPoll);
                        if (remaining <= 0) { cancel(); break; }
                        wait(Math.min(remaining, 500));
                    }
                }
            } finally { subscription.close(); }
        }
        interface Subscription { AutoCloseable open(Consumer<JSONObject> emit) throws Exception; }

        synchronized void emit(JSONObject item) {
            if (stopped) return;
            try {
                validate(item);
                String data = item.toString();
                if (data.length() > 24 * 1024) throw new IllegalArgumentException("Danmaku event too large");
                while (queue.size() >= 256 || bytes + data.length() > 512 * 1024) bytes -= queue.removeFirst().length();
                queue.addLast(data); bytes += data.length();
                if ("error".equals(item.optString("state"))) stop();
            } catch (Exception error) { fail(error); }
        }
        synchronized void fail(Throwable error) {
            if (stopped) return;
            queue.clear(); bytes = 0;
            try {
                String message = error.getMessage();
                if (message == null || message.trim().isEmpty()) message = error.getClass().getSimpleName();
                String data = new JSONObject().put("state", "error").put("msg", message.substring(0, Math.min(512, message.length()))).toString();
                queue.add(data); bytes = data.length();
            } catch (Exception ignored) { }
            stop();
        }
        synchronized JSONObject poll() throws Exception {
            lastPoll = SystemClock.elapsedRealtime();
            JSONArray values = new JSONArray();
            while (!queue.isEmpty() && values.length() < 128) {
                String data = queue.removeFirst(); bytes -= data.length(); values.put(new JSONObject(data));
            }
            return new JSONObject().put("events", values).put("closed", stopped && queue.isEmpty());
        }
        synchronized void cancel() { queue.clear(); bytes = 0; stop(); }
        synchronized void stop() { stopped = true; notifyAll(); }

        static void validate(JSONObject item) throws Exception {
            if (item == null) throw new IllegalArgumentException("Missing danmaku event");
            if (item.has("state")) {
                Object state = item.opt("state");
                if (item.has("text") || !(state instanceof String)
                        || !(state.equals("ready") || state.equals("retrying") || state.equals("error")))
                    throw new IllegalArgumentException("Invalid danmaku state");
                if (item.has("msg") && (!(item.opt("msg") instanceof String) || item.getString("msg").length() > 512))
                    throw new IllegalArgumentException("Invalid danmaku message");
                return;
            }
            Object text = item.opt("text");
            if (!(text instanceof String) || ((String) text).trim().isEmpty() || ((String) text).length() > 4096)
                throw new IllegalArgumentException("Invalid danmaku text");
            double type = number(item, "type", 1), size = number(item, "size", 0);
            if (!(type == 1 || type == 4 || type == 5 || type == 6) || size < 0 || size > 96)
                throw new IllegalArgumentException("Invalid danmaku type or size");
            rgb(number(item, "color", 0xffffff));
            if (item.has("colors")) {
                JSONArray colors = item.optJSONArray("colors");
                if (colors == null || colors.length() < 2 || colors.length() > 8)
                    throw new IllegalArgumentException("Invalid danmaku colors");
                for (int i = 0; i < colors.length(); i++) {
                    Object color = colors.opt(i);
                    if (!(color instanceof Number)) throw new IllegalArgumentException("Invalid danmaku color");
                    rgb(((Number) color).doubleValue());
                }
            }
        }
        private static double number(JSONObject item, String key, double fallback) {
            if (!item.has(key)) return fallback;
            Object value = item.opt(key);
            if (!(value instanceof Number) || !Double.isFinite(((Number) value).doubleValue()))
                throw new IllegalArgumentException("Invalid danmaku " + key);
            return ((Number) value).doubleValue();
        }
        private static void rgb(double value) {
            if (!Double.isFinite(value) || value < 0 || value > 0xffffff || value != Math.rint(value))
                throw new IllegalArgumentException("Invalid danmaku color");
        }
    }
}
