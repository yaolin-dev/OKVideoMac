package com.okvideomac.dexbridge;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.LongSupplier;

/** Bounded, monotonic, request-owned evidence. Contains no URLs or credentials. */
final class MediaFailureState {
    static final class Failure {
        final String kind; final int status; final long sequence, at;
        Failure(String kind, int status, long sequence, long at) {
            this.kind = kind; this.status = status; this.sequence = sequence; this.at = at;
        }
    }
    private final LongSupplier clock;
    private final Map<String, Long> latest = new LinkedHashMap<>();
    private final Map<String, Failure> failures = new LinkedHashMap<>();
    private long sequence;
    MediaFailureState() { this(() -> System.nanoTime() / 1_000_000); }
    MediaFailureState(LongSupplier clock) { this.clock = clock; }
    synchronized long begin(String resource) {
        long next = ++sequence;
        latest.remove(resource); latest.put(resource, next); failures.remove(resource);
        while (latest.size() > 64) {
            String first = latest.keySet().iterator().next(); latest.remove(first); failures.remove(first);
        }
        return next;
    }
    synchronized void record(String resource, long owner, String kind, int status, boolean cancelled) {
        if (cancelled || !Long.valueOf(owner).equals(latest.get(resource))) return;
        if (kind == null) failures.remove(resource);
        else failures.put(resource, new Failure(kind, status, owner, clock.getAsLong()));
    }
    synchronized Failure current() {
        long now = clock.getAsLong();
        failures.values().removeIf(value -> now - value.at > 90_000 || now < value.at);
        Failure result = null;
        for (Failure value : failures.values()) if (result == null || value.sequence > result.sequence) result = value;
        return result;
    }
    synchronized long age(Failure failure) { return Math.max(0, clock.getAsLong() - failure.at); }
    synchronized void clear() { latest.clear(); failures.clear(); }
    /** Only host classifications can terminate a native HTTP retry. */
    static String terminalReason(String kind) {
        if (kind == null) return null;
        switch (kind) {
            case "non_media_response":
            case "empty_playback_address":
            case "invalid_range_response":
            case "plugin":
            case "unsupported":
            case "dns":
            case "tls": return kind;
            default: return null;
        }
    }
    static String transport(Throwable error) {
        for (int depth = 0; error != null && depth < 12; depth++, error = error.getCause()) {
            if (error instanceof javax.net.ssl.SSLException) return "tls";
            if (error instanceof java.net.UnknownHostException) return "dns";
            if (error instanceof java.net.SocketTimeoutException || error instanceof java.util.concurrent.TimeoutException) return "timeout";
            if (error instanceof java.net.ConnectException || error instanceof java.net.NoRouteToHostException
                    || error instanceof java.net.SocketException || error instanceof java.io.EOFException
                    || error instanceof java.util.concurrent.RejectedExecutionException) return "transport";
        }
        return null;
    }
}
