package com.okvideomac.dexbridge;

import android.content.Context;
import com.github.catvod.net.HostRedirectPolicy;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.TimeUnit;
import org.json.*;
import okhttp3.*;
import okio.ByteString;

/** Private loopback transport shared by native APIs, script preflight and Node.
 * No process cookie jar, disk cache, URL logging, or change to platform TLS trust.
 */
final class SourceNetworkRelay {
    static final String PREFIX = "/v1/source-network/";
    private static final int MAX_BODY = 64 * 1024 * 1024;
    private static final long TTL = 24 * 60 * 60_000L;
    private static final Map<String, Entry> sessions = new LinkedHashMap<>();
    private static final Set<String> HOP = new HashSet<>(Arrays.asList("connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade"));
    private static final OkHttpClient BASE = new OkHttpClient();
    static final class Entry {
        final SourceNetworkContext context;
        long touched = android.os.SystemClock.elapsedRealtime();
        Entry(SourceNetworkContext context) { this.context = context; }
    }
    static synchronized String create(Context context, JSONObject input) throws Exception {
        SourceNetworkContext captured = new SourceNetworkContext(context, input);
        long now = android.os.SystemClock.elapsedRealtime();
        sessions.values().removeIf(entry -> now - entry.touched > TTL);
        for (Map.Entry<String, Entry> candidate : sessions.entrySet()) {
            SourceNetworkContext previous = candidate.getValue().context;
            if (previous.configurationID.equals(captured.configurationID) && previous.hosts.equals(captured.hosts)
                    && previous.policy.equals(captured.policy)) {
                candidate.getValue().touched = now;
                return candidate.getKey();
            }
        }
        if (sessions.size() >= 256) throw new IOException("Source network session capacity reached");
        String token = UUID.randomUUID().toString();
        sessions.put(token, new Entry(captured));
        return token;
    }
    static synchronized SourceNetworkContext get(String token) throws IOException {
        Entry entry = sessions.get(token);
        if (entry == null || android.os.SystemClock.elapsedRealtime() - entry.touched > TTL) {
            sessions.remove(token); throw new IOException("source_session_expired");
        }
        entry.touched = android.os.SystemClock.elapsedRealtime();
        return entry.context;
    }
    static synchronized void remove(String token) { sessions.remove(token); }
    static String encode(String value) { return ByteString.encodeUtf8(value).base64(); }
    static String decode(String value) throws IOException {
        ByteString bytes = value == null ? null : ByteString.decodeBase64(value);
        if (bytes == null) throw new IOException("Invalid source request metadata");
        return bytes.utf8();
    }
    static void serve(Socket socket, BufferedInputStream input, BufferedOutputStream output,
                      String token, String method, Map<String, String> incoming) throws Exception {
        boolean committed = false;
        try {
            SourceNetworkContext context = get(token);
            StringBuilder encoded = new StringBuilder();
            for (int i = 0; i < 4; i++) encoded.append(incoming.getOrDefault("x-okvideo-target-" + i, ""));
            HttpUrl url = HttpUrl.parse(decode(encoded.toString()));
            if (url == null || !url.username().isEmpty() || !url.password().isEmpty()) throw new IOException("Invalid source request URL");
            JSONObject options = new JSONObject(decode(incoming.get("x-okvideo-options")));
            String mode = options.optString("redirect", "follow");
            if (!Arrays.asList("follow", "manual", "noDowngrade", "sameOriginNoDowngrade").contains(mode)) throw new IOException("Invalid source redirect mode");
            double timeout = options.optDouble("timeout", 30);
            if (!Double.isFinite(timeout) || timeout <= 0 || timeout > 3600) throw new IOException("Invalid source timeout");
            byte[] body = readBody(input, incoming);
            Request.Builder request = new Request.Builder().url(url);
            Set<String> requestHop = new HashSet<>(HOP);
            for (String name : incoming.getOrDefault("connection", "").split(",")) requestHop.add(name.trim().toLowerCase(Locale.ROOT));
            for (Map.Entry<String, String> header : incoming.entrySet()) {
                String name = header.getKey().toLowerCase(Locale.ROOT);
                if (!requestHop.contains(name) && !name.startsWith("x-okvideo-") && !name.equals("host")
                        && !name.equals("content-length") && !name.equals("proxy-authorization"))
                    request.header(header.getKey(), header.getValue());
            }
            boolean hasBody = !"GET".equals(method) && !"HEAD".equals(method);
            if (!hasBody && body.length != 0) throw new IOException("Unexpected source request body");
            request.method(method, hasBody ? RequestBody.create(null, body) : null);
            HostRedirectPolicy redirects = new HostRedirectPolicy(url, mode, options.optInt("maximumRedirects", 10), context.policyHeaderNames, false,
                    options.has("fallbackProxy") ? MediaRequestNetworkPolicy.decode(options.getString("fallbackProxy")) : null);
            org.json.JSONArray chain = options.optJSONArray("proxyChain");
            if (chain != null) {
                if (chain.length() > 20) throw new java.net.ProtocolException("source_redirect_limit");
                for (int i = 0; i < chain.length(); i++) {
                    HttpUrl hop = HttpUrl.parse(chain.getString(i));
                    if (hop == null || !hop.username().isEmpty() || !hop.password().isEmpty())
                        throw new IOException("Invalid source routing chain");
                    redirects.routingChain.add(hop);
                }
            }
            request.tag(HostRedirectPolicy.class, redirects);
            if (options.optBoolean("cookies", false)) request.tag(SourceNetworkContext.Cookies.class,
                    new SourceNetworkContext.Cookies(url, incoming.get("cookie")));
            OkHttpClient client = context.client(BASE.newBuilder().connectTimeout((long)(timeout * 1000), TimeUnit.MILLISECONDS)
                    .readTimeout((long)(timeout * 1000), TimeUnit.MILLISECONDS).writeTimeout((long)(timeout * 1000), TimeUnit.MILLISECONDS).build());
            Call call = client.newCall(request.build());
            try (MediaRequestLifetime lifetime = new MediaRequestLifetime(socket, input, true)) {
                lifetime.attach(call::cancel); lifetime.checkConnected();
                try (Response response = call.execute()) {
                    StringBuilder head = new StringBuilder("HTTP/1.1 ").append(response.code()).append(" Response\r\n");
                    Set<String> responseHop = new HashSet<>(HOP);
                    for (String name : response.header("Connection", "").split(",")) responseHop.add(name.trim().toLowerCase(Locale.ROOT));
                    for (int i = 0; i < response.headers().size(); i++) {
                        String name = response.headers().name(i), lower = name.toLowerCase(Locale.ROOT);
                        if (!responseHop.contains(lower) && !lower.startsWith("x-okvideo-"))
                            head.append(name).append(": ").append(response.headers().value(i)).append("\r\n");
                    }
                    JSONArray hops = new JSONArray();
                    for (Response hop : redirects.redirects) hops.put(new JSONObject().put("status", hop.code())
                            .put("source", hop.request().url().toString()).put("destination", hop.request().url().resolve(hop.header("Location")).toString()));
                    // Control metadata is private to the loopback response, never sent upstream.
                    head.append("X-OKVideo-URL: ").append(encode(response.request().url().toString())).append("\r\n")
                        .append("X-OKVideo-Redirects: ").append(encode(hops.toString())).append("\r\nConnection: close\r\n\r\n");
                    committed = true; output.write(head.toString().getBytes(StandardCharsets.ISO_8859_1)); output.flush();
                    if (!"HEAD".equals(method) && response.body() != null) {
                        byte[] buffer = new byte[32768]; InputStream stream = response.body().byteStream(); int count;
                        while ((count = stream.read(buffer)) >= 0) { lifetime.checkConnected(); output.write(buffer, 0, count); output.flush(); }
                    }
                }
            }
        } catch (Exception error) {
            if (committed) return; // Truncated body: close, never append a second HTTP response.
            String category = ("Unsupported media system proxy".equals(error.getMessage()) || "Unsupported media SOCKS proxy".equals(error.getMessage())) ? "unsupported_proxy"
                    : error instanceof SocketTimeoutException ? "timeout"
                    : error instanceof UnknownHostException ? "dns"
                    : error instanceof javax.net.ssl.SSLException ? "tls"
                    : "source_cookie_storage".equals(error.getMessage()) ? "cookie_storage"
                    : "source_session_expired".equals(error.getMessage()) ? "session_expired"
                    : "source_redirect_limit".equals(error.getMessage()) ? "redirect_limit"
                    : "source_redirect_rejected".equals(error.getMessage()) ? "redirect_rejected" : "transport";
            output.write(("HTTP/1.1 502 Source transport failed\r\nX-OKVideo-Error: " + category
                    + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
            output.flush();
        }
    }
    private static byte[] readBody(BufferedInputStream input, Map<String, String> headers) throws IOException {
        String transfer = headers.get("transfer-encoding");
        if (transfer != null) {
            if (!"chunked".equalsIgnoreCase(transfer) || headers.containsKey("content-length")) throw new IOException("Invalid source body framing");
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            while (true) {
                String line = BridgeServer.readLine(input).split(";", 2)[0]; final int size;
                try { size = Integer.parseInt(line.trim(), 16); } catch (RuntimeException error) { throw new IOException("Invalid source chunk"); }
                if (size < 0 || size > MAX_BODY - body.size()) throw new IOException("Source request body too large");
                if (size == 0) { if (!BridgeServer.readHeaders(input).isEmpty()) throw new IOException("Source request trailers unsupported"); break; }
                body.write(BridgeServer.readExactly(input, size));
                if (!BridgeServer.readLine(input).isEmpty()) throw new IOException("Invalid source chunk framing");
            }
            return body.toByteArray();
        }
        final int size;
        try { size = Integer.parseInt(headers.getOrDefault("content-length", "0")); }
        catch (RuntimeException error) { throw new IOException("Invalid source body size"); }
        if (size < 0 || size > MAX_BODY) throw new IOException("Source request body too large");
        return BridgeServer.readExactly(input, size);
    }
}
