package com.github.catvod.net;

import java.net.ProtocolException;
import java.util.*;
import okhttp3.*;

/** Optional host contract. Untagged Spider requests retain upstream behavior. */
public final class HostRedirectPolicy {
    public final HttpUrl origin;
    private final String mode;
    private final int maximum;
    private final Set<String> sensitiveHeaders;
    private final boolean media;
    final java.net.ProxySelector fallback;
    public final List<HttpUrl> routingChain = new ArrayList<>();
    public final List<Response> redirects = new ArrayList<>();

    public HostRedirectPolicy(HttpUrl origin, String mode, int maximum, Set<String> sensitiveHeaders) {
        this(origin, mode, maximum, sensitiveHeaders, false);
    }
    public HostRedirectPolicy(HttpUrl origin, String mode, int maximum, Set<String> sensitiveHeaders, boolean media) {
        this(origin, mode, maximum, sensitiveHeaders, media, null);
    }
    public HostRedirectPolicy(HttpUrl origin, String mode, int maximum, Set<String> sensitiveHeaders, boolean media, java.net.ProxySelector fallback) {
        this.fallback = fallback;
        this.media = media;
        this.origin = origin;
        this.mode = mode;
        this.maximum = Math.max(0, Math.min(20, maximum));
        this.sensitiveHeaders = new HashSet<>(sensitiveHeaders);
    }
    public boolean manual() { return "manual".equals(mode); }
    Request redirect(Response response, Request next) throws ProtocolException {
        if (redirects.size() >= maximum) throw new ProtocolException("source_redirect_limit");
        HttpUrl from = response.request().url(), to = next.url();
        if (("noDowngrade".equals(mode) || "sameOriginNoDowngrade".equals(mode))
                && "https".equals(from.scheme()) && !"https".equals(to.scheme()))
            throw new ProtocolException("source_redirect_rejected");
        if ("sameOriginNoDowngrade".equals(mode) && !sameOrigin(origin, to))
            throw new ProtocolException("source_redirect_rejected");
        Request.Builder builder = next.newBuilder();
        // Policy headers are re-evaluated against each destination by the SDK.
        for (String name : sensitiveHeaders) builder.removeHeader(name);
        if (!sameOrigin(from, to)) for (String name : Arrays.asList("Authorization", "Cookie", "Proxy-Authorization", "Host"))
            builder.removeHeader(name);
        if (media && !sameOrigin(from, to)) for (String name : next.headers().names()) {
            if (!Arrays.asList("range", "if-range", "user-agent", "referer", "origin", "accept", "accept-language", "accept-encoding").contains(name.toLowerCase(Locale.ROOT))) builder.removeHeader(name);
        }
        redirects.add(response.newBuilder().body(ResponseBody.EMPTY).build());
        return builder.build();
    }
    public static boolean sameOrigin(HttpUrl a, HttpUrl b) {
        return a.scheme().equals(b.scheme()) && a.host().equals(b.host()) && a.port() == b.port();
    }
}
