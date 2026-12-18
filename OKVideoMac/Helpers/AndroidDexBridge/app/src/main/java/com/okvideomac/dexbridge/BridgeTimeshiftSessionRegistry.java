package com.okvideomac.dexbridge;

import com.github.catvod.net.Net;
import org.json.JSONObject;
import java.io.IOException;
import java.net.URI;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Pattern;

/** A timeshift control URL is an owned Result endpoint, never a media URL. */
final class BridgeTimeshiftSessionRegistry {
    static final String PREFIX = "/proxy/timeshift/";
    static final int MAX_BYTES = 2 * 1024 * 1024;
    static final long TIMEOUT_MS = 15_000;
    private static final long TTL_MS = 2 * 60 * 60_000L;
    private static final int MAX_SESSIONS = 512;
    private static final Pattern MARKER = Pattern.compile("\\{time\\}|%7btime%7d", Pattern.CASE_INSENSITIVE);
    private static final Map<String, Session> SESSIONS = new LinkedHashMap<>();

    private BridgeTimeshiftSessionRegistry() { }

    static synchronized void secure(JSONObject result, BridgeProviderOwnerRegistry.Binding owner) {
        JSONObject timeshift = result.optJSONObject("timeshift");
        if (timeshift == null || owner == null) return;
        String template = timeshift.optString("url", "").trim();
        if (template.length() > 32768 || !MARKER.matcher(template).find()) return;
        URI target;
        try { target = URI.create(replaceTime(template, 0)); }
        catch (IllegalArgumentException invalid) { return; }
        if (target.getHost() == null || target.getUserInfo() != null
                || !("http".equalsIgnoreCase(target.getScheme()) || "https".equalsIgnoreCase(target.getScheme()))) return;
        if (target.getPort() == BridgeServer.PORT && loopback(target.getHost())
                && target.getPath().startsWith(PREFIX)) {
            Session existing = get(target.getPath().substring(PREFIX.length()));
            if (existing == null || !owner.sameOwner(existing.owner)) {
                throw new IllegalStateException("Timeshift session expired or belongs to another provider");
            }
            return;
        }
        prune();
        while (SESSIONS.size() >= MAX_SESSIONS) remove(SESSIONS.keySet().iterator().next());
        Session session = new Session(UUID.randomUUID().toString(), template, owner);
        try { timeshift.put("url", "http://127.0.0.1:" + BridgeServer.PORT + PREFIX + session.id + "?time={time}"); }
        catch (org.json.JSONException error) { throw new IllegalStateException("Invalid timeshift result", error); }
        SESSIONS.put(session.id, session);
    }

    static synchronized Session get(String id) {
        prune();
        Session session = SESSIONS.get(id);
        if (session != null) session.expiresAt = System.currentTimeMillis() + TTL_MS;
        return session;
    }

    static synchronized Operation begin(String id, String rawTime) throws IOException {
        if (rawTime == null || !rawTime.matches("[0-9]{1,19}")) throw new IOException("Invalid timeshift time");
        long time;
        try { time = Long.parseLong(rawTime); }
        catch (NumberFormatException error) { throw new IOException("Invalid timeshift time"); }
        Session session = get(id);
        if (session == null) throw new IOException("Timeshift session expired");
        if (session.active != null) session.active.cancel();
        Operation operation = new Operation(session, time);
        session.active = operation;
        return operation;
    }

    private static void prune() {
        for (String id : new java.util.ArrayList<>(SESSIONS.keySet())) {
            if (!SESSIONS.get(id).current()) remove(id);
        }
    }

    private static void remove(String id) {
        Session old = SESSIONS.remove(id);
        if (old != null && old.active != null) old.active.cancel();
    }

    private static String replaceTime(String template, long time) {
        return MARKER.matcher(template).replaceAll(Long.toString(time));
    }

    private static boolean loopback(String host) {
        return "127.0.0.1".equals(host) || "localhost".equalsIgnoreCase(host)
                || "::1".equals(host) || "[::1]".equals(host);
    }

    static final class Session {
        final String id, template;
        final BridgeProviderOwnerRegistry.Binding owner;
        final long epoch;
        volatile long expiresAt = System.currentTimeMillis() + TTL_MS;
        volatile Operation active;

        Session(String id, String template, BridgeProviderOwnerRegistry.Binding owner) {
            this.id = id; this.template = template; this.owner = owner;
            this.epoch = ProviderMediaEpoch.current(owner.jarKey);
        }

        boolean current() {
            return expiresAt >= System.currentTimeMillis() && epoch == ProviderMediaEpoch.current(owner.jarKey);
        }
    }

    static final class Operation implements AutoCloseable {
        final Session session;
        final long time;
        final long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(TIMEOUT_MS);
        private final AtomicBoolean cancelled = new AtomicBoolean();
        private volatile Net network;
        private volatile Thread runner;

        Operation(Session session, long time) { this.session = session; this.time = time; }

        void requireCurrent() throws IOException {
            if (cancelled.get() || Thread.currentThread().isInterrupted() || session.active != this
                    || !session.current() || System.nanoTime() >= deadline) {
                throw new IOException("Timeshift request cancelled or expired");
            }
        }

        String endpoint() throws IOException { requireCurrent(); return replaceTime(session.template, time); }

        void attach(Net network) throws IOException {
            synchronized (BridgeTimeshiftSessionRegistry.class) {
                this.network = network;
                if (cancelled.get()) { network.close(); throw new IOException("Timeshift request cancelled"); }
                requireCurrent();
            }
        }

        void attachRunner() throws IOException {
            synchronized (BridgeTimeshiftSessionRegistry.class) {
                requireCurrent();
                runner = Thread.currentThread();
            }
        }

        void detach() {
            synchronized (BridgeTimeshiftSessionRegistry.class) { runner = null; network = null; }
        }

        void cancel() {
            synchronized (BridgeTimeshiftSessionRegistry.class) {
                cancelled.set(true);
                Net net = network;
                if (net != null) net.close();
                Thread thread = runner;
                if (thread != null) thread.interrupt();
            }
        }

        @Override public void close() {
            // Detach before a pooled worker can be assigned unrelated work.
            synchronized (BridgeTimeshiftSessionRegistry.class) {
                runner = null; network = null;
                if (session.active == this) session.active = null;
            }
        }
    }
}
