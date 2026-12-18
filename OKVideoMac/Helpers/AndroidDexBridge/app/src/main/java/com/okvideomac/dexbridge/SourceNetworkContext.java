package com.okvideomac.dexbridge;

import android.content.Context;
import com.github.catvod.net.OkHttp;
import java.io.IOException;
import java.util.*;
import org.json.*;
import okhttp3.*;

/** Captured configuration; no global settings are consulted after construction.
 * The SDK policy lease covers DNS, proxy authentication and redirect headers.
 * It is released once headers arrive: a movie body never pins another source.
 */
final class SourceNetworkContext {
    final String configurationID;
    final List<String> hosts;
    final ConfigurationNetworkPolicy policy;
    private final DexSpiderRegistry registry;
    final Set<String> policyHeaderNames;
    private final String cookieScope;
    static final class Cookies {
        final HttpUrl origin;
        final String explicit;
        Cookies(HttpUrl origin, String explicit) { this.origin = origin; this.explicit = explicit; }
    }

    SourceNetworkContext(Context context, JSONObject input) throws Exception {
        configurationID = input.getString("configurationID");
        if (configurationID.isEmpty() || configurationID.length() > 256) throw new IOException("Invalid source context");
        JSONArray aliases = input.optJSONArray("hosts");
        if (aliases != null && (aliases.length() > 1024 || aliases.toString().length() > 131072))
            throw new IOException("Invalid source hosts");
        hosts = ConfigurationHostPolicy.hostMappings(aliases);
        policy = ConfigurationNetworkPolicy.fromRequest(input);
        registry = DexSpiderRegistry.get(context);
        cookieScope = configurationID + "\u0000" + new JSONArray(hosts) + "\u0000" + policy.identity;
        Set<String> names = new HashSet<>();
        JSONArray rules = policy.json().getJSONArray("headers");
        for (int i = 0; i < rules.length(); i++) rules.getJSONObject(i).getJSONObject("header").keys().forEachRemaining(names::add);
        policyHeaderNames = Collections.unmodifiableSet(names);
    }

    OkHttpClient client(OkHttpClient base) {
        OkHttpClient.Builder builder = OkHttp.hostBuilder()
                .connectTimeout(base.connectTimeoutMillis(), java.util.concurrent.TimeUnit.MILLISECONDS)
                .readTimeout(base.readTimeoutMillis(), java.util.concurrent.TimeUnit.MILLISECONDS)
                .writeTimeout(base.writeTimeoutMillis(), java.util.concurrent.TimeUnit.MILLISECONDS)
                .callTimeout(base.callTimeoutMillis(), java.util.concurrent.TimeUnit.MILLISECONDS)
                .retryOnConnectionFailure(false).cookieJar(CookieJar.NO_COOKIES);
        builder.networkInterceptors().add(0, chain -> {
            Request request = chain.request();
            Cookies mode = request.tag(Cookies.class);
            if (mode == null) return chain.proceed(request);
            BridgeSiteCookies jar = registry.sourceNetworkCookies(cookieScope);
            String cookie = mode.explicit != null && com.github.catvod.net.HostRedirectPolicy.sameOrigin(mode.origin, request.url())
                    ? mode.explicit : jar.getCookie(request.url().toString());
            Request.Builder outgoing = request.newBuilder().removeHeader("Cookie");
            if (!cookie.isEmpty()) outgoing.header("Cookie", cookie);
            Response response = chain.proceed(outgoing.build());
            for (String value : response.headers("Set-Cookie")) {
                if (!jar.setCookie(request.url().toString(), value)) {
                    // Ignore unparseable server cookies as platform stores do;
                    // a valid cookie that could not be saved is a real failure.
                    if (Cookie.parse(request.url(), value) != null) {
                        response.close(); throw new IOException("source_cookie_storage");
                    }
                }
            }
            return response;
        });
        builder.interceptors().add(0, chain -> {
            try (ConfigurationHostPolicy.Lease lease = registry.acquireSourceNetwork(configurationID, hosts, policy)) {
                return chain.proceed(chain.request());
            } catch (InterruptedException cancelled) {
                Thread.currentThread().interrupt(); throw new IOException("Source request cancelled");
            } catch (IllegalStateException busy) { throw new IOException("Source network context is busy"); }
        });
        return builder.build();
    }
}
