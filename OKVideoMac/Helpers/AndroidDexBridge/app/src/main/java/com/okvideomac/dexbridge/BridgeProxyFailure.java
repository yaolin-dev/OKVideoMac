package com.okvideomac.dexbridge;

import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** A bounded, allowlisted diagnostic. Never copy provider messages, URLs or credentials. */
final class BridgeProxyFailure extends RuntimeException {
    final String stage;
    BridgeProxyFailure(String stage) { this(stage, null); }
    BridgeProxyFailure(String stage, Throwable cause) { super("Provider proxy failed", cause); this.stage = stage; }

    private static final Pattern STATUS = Pattern.compile("(?i)^response code: ([1-5][0-9]{2})$");
    static String diagnostic(Throwable error) {
        StringBuilder result = new StringBuilder();
        Set<Throwable> seen = Collections.newSetFromMap(new IdentityHashMap<>());
        for (int depth = 0; error != null && depth < 12 && seen.add(error); depth++, error = error.getCause()) {
            if (depth > 0) result.append(" <- ");
            if (error instanceof MediaProbeBudget.ResponseFailure) result.append(((MediaProbeBudget.ResponseFailure)error).reason);
            else if (error instanceof BridgeProxyFailure) result.append(((BridgeProxyFailure) error).stage);
            else result.append(safeType(error.getClass()));
            String hint = hint(error.getMessage());
            if (!hint.isEmpty()) result.append('[').append(hint).append(']');
            // Anonymous positions still distinguish provider frames from host/SDK failures.
            StackTraceElement[] frames = error.getStackTrace();
            for (int i = 0; i < Math.min(frames.length, 3); i++) {
                String name = frames[i].getClassName();
                result.append('@').append(name.startsWith("com.okvideomac.dexbridge.") ? "host" :
                        name.startsWith("java.") || name.startsWith("android.") ? "platform" : "provider");
                result.append(':').append(frames[i].getLineNumber());
            }
        }
        return result.toString();
    }
    private static String safeType(Class<?> type) {
        String name = type.getName();
        if (name.startsWith("java.") || name.startsWith("javax.net.") || name.startsWith("android.")) return type.getSimpleName();
        return "ProviderException";
    }
    private static String hint(String message) {
        if (message == null) return "";
        Matcher status = STATUS.matcher(message);
        if (status.matches()) return "upstreamHTTP=" + status.group(1);
        if (message.equals("missing response header: Content-Length")) return "missingContentLength";
        if (message.equals("missing response header: Content-Range")) return "missingContentRange";
        if (message.startsWith("invalid `Content-Range`: ")) return "invalidContentRange";
        if (message.startsWith("invalid Range: ")) return "invalidRange";
        return "messageRedacted";
    }
}
