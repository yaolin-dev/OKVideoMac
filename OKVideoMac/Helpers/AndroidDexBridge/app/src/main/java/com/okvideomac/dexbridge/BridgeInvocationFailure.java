package com.okvideomac.dexbridge;

import java.io.IOException;
import java.util.concurrent.CancellationException;

/** Host-owned classification; never infers a deleted movie from an empty list. */
final class BridgeInvocationFailure {
    static String message(Throwable error) {
        StringBuilder result = new StringBuilder();
        java.util.Set<Throwable> seen = java.util.Collections.newSetFromMap(new java.util.IdentityHashMap<>());
        for (int depth = 0; error != null && depth < 4 && seen.add(error); depth++, error = error.getCause()) {
            if (result.length() > 0) result.append(" <- ");
            result.append(error.getClass().getSimpleName());
            String text = error.getMessage();
            if (text != null && !text.trim().isEmpty()) result.append(": ").append(text, 0, Math.min(text.length(), 512));
        }
        return result.toString();
    }

    static String kind(Throwable error) {
        // Walk wrapped provider/reflection failures without unbounded cycles.
        for (int depth = 0; error != null && depth < 16; depth++, error = error.getCause()) {
            if (error instanceof CancellationException || error instanceof InterruptedException)
                return "cancelled";
            if (error instanceof BridgePlaybackAuthorization.EmptyPlaybackAddress) return "emptyPlaybackURL";
            if (error instanceof ProviderDetailRecovery.Unavailable)
                return "sourceUnavailable";
            if (error instanceof IOException) return "network";
            if (error instanceof IllegalArgumentException && error.getMessage() != null
                    && error.getMessage().contains("Expected URL scheme")) return "sourceEntry";
        }
        return "provider";
    }
}
