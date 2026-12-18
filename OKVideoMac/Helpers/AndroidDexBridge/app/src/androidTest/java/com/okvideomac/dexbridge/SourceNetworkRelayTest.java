package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import android.content.Context;
import com.github.catvod.net.HostRedirectPolicy;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import org.json.*;
import org.junit.*;
import static org.junit.Assert.*;
import okhttp3.*;

public final class SourceNetworkRelayTest {
    private final Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
    private final List<String> tokens = new ArrayList<>();
    private final OkHttpClient local = new OkHttpClient.Builder().proxy(Proxy.NO_PROXY).followRedirects(false)
            .readTimeout(8, TimeUnit.SECONDS).build();
    @Before public void start() throws Exception {
        BridgeServer.start(context);
        long end = System.currentTimeMillis() + 2000;
        while (true) {
            try (Response response = local.newCall(new Request.Builder().url("http://127.0.0.1:9978/health").build()).execute()) {
                if (response.code() == 200) break;
            } catch (IOException error) { if (System.currentTimeMillis() > end) throw error; Thread.sleep(25); }
        }
    }
    @After public void cleanup() throws Exception {
        for (String token : tokens) SourceNetworkRelay.remove(token);
        try (ConfigurationHostPolicy.Lease lease = DexSpiderRegistry.get(context).acquireSourceNetwork(
                "network-relay-reset", Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM)) { }
    }
    private String token(JSONObject policy, String... hosts) throws Exception {
        JSONObject payload = new JSONObject().put("configurationID", UUID.randomUUID().toString())
                .put("networkPolicy", policy).put("hosts", new JSONArray(Arrays.asList(hosts)));
        String token = SourceNetworkRelay.create(context, payload); tokens.add(token); return token;
    }
    private JSONObject headers(String value) throws Exception {
        return new JSONObject().put("headers", new JSONArray().put(new JSONObject().put("host", "origin.invalid")
                .put("header", new JSONObject().put("X-Policy", value))));
    }
    private Request request(String token, String url, String mode, int max) throws Exception {
        return new Request.Builder().url("http://127.0.0.1:9978" + SourceNetworkRelay.PREFIX + token)
                .header("X-OKVideo-Target-0", SourceNetworkRelay.encode(url))
                .header("X-OKVideo-Options", SourceNetworkRelay.encode(new JSONObject().put("redirect", mode)
                        .put("maximumRedirects", max).put("timeout", 4).toString())).build();
    }
    @Test public void capturedHostsHeadersAndConfigurationSurviveAnotherSource() throws Exception {
        try (NetworkFixtureServer server = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.text(r.headers.getOrDefault("x-policy", "none")))) {
            String a = token(headers("a"), "origin.invalid=127.0.0.1");
            String b = token(headers("b"), "origin.invalid=127.0.0.1");
            for (String selected : Arrays.asList(a, b, a)) {
                try (Response response = local.newCall(request(selected, "http://origin.invalid:" + server.port() + "/api", "follow", 10)).execute()) {
                    assertEquals(200, response.code()); assertEquals(selected.equals(a) ? "a" : "b", response.body().string());
                    assertTrue(SourceNetworkRelay.decode(response.header("X-OKVideo-URL")).contains("origin.invalid"));
                }
                NetworkFixtureServer.Received sent = server.take();
                for (String key : sent.headers.keySet()) assertFalse(key.startsWith("x-okvideo-"));
            }
        }
    }
    @Test public void redirectUsesFongMiProxyInheritanceAndNewRuleReplacement() throws Exception {
        try (NetworkFixtureServer second = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.text("second"));
             NetworkFixtureServer first = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.redirect(302,
                r.path.contains("origin.invalid") ? "http://inherited.invalid/next" : "http://different.invalid/final"))) {
            JSONObject policy = headers("private").put("proxy", new JSONArray()
                .put(new JSONObject().put("hosts", new JSONArray().put("origin.invalid")).put("urls", new JSONArray().put("http://127.0.0.1:"+first.port())))
                .put(new JSONObject().put("hosts", new JSONArray().put("different.invalid")).put("urls", new JSONArray().put("http://127.0.0.1:"+second.port()))));
            try (Response response = local.newCall(request(token(policy), "http://origin.invalid/start", "follow", 10).newBuilder()
                    .header("Authorization", "Bearer fixture").header("Cookie", "fixture=secret").build()).execute()) {
                assertEquals(200, response.code()); assertEquals("second", response.body().string());
                assertEquals(2, new JSONArray(SourceNetworkRelay.decode(response.header("X-OKVideo-Redirects"))).length());
            }
            NetworkFixtureServer.Received origin = first.take(), inherited = first.take(), target = second.take();
            assertEquals("private", origin.headers.get("x-policy"));
            for (NetworkFixtureServer.Received r : Arrays.asList(inherited, target)) {
                assertNull(r.headers.get("authorization")); assertNull(r.headers.get("cookie")); assertNull(r.headers.get("x-policy"));
            }
            assertEquals("http://inherited.invalid/next", inherited.path);
            assertEquals("http://different.invalid/final", target.path);
        }
    }
    @Test public void nodeOwnedRedirectChainInheritsTheMostRecentMatchingProxy() throws Exception {
        try (NetworkFixtureServer first = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.text("first"));
             NetworkFixtureServer second = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.text("second"))) {
            JSONObject policy = new JSONObject().put("proxy", new JSONArray()
                .put(new JSONObject().put("hosts", new JSONArray().put("origin.invalid")).put("urls", new JSONArray().put("http://127.0.0.1:"+first.port())))
                .put(new JSONObject().put("hosts", new JSONArray().put("replacement.invalid")).put("urls", new JSONArray().put("http://127.0.0.1:"+second.port()))));
            String token = token(policy);
            JSONObject options = new JSONObject().put("redirect", "manual").put("proxyChain", new JSONArray()
                .put("http://origin.invalid/start").put("http://replacement.invalid/next").put("http://unmatched.invalid/next"));
            try (Response response = local.newCall(request(token, "http://final.invalid/end", "manual", 20).newBuilder()
                    .header("X-OKVideo-Options", SourceNetworkRelay.encode(options.toString())).build()).execute()) {
                assertEquals(200, response.code()); assertEquals("second", response.body().string());
            }
            assertEquals("http://final.invalid/end", second.take().path); assertTrue(first.requests.isEmpty());
            // A separate operation does not inherit that chain.
            try (Response response = local.newCall(request(token, "http://origin.invalid/start", "manual", 20)).execute()) {
                assertEquals("first", response.body().string());
            }
            first.take();
        }
    }
    @Test public void redirectManualLimitAndSameOriginRejection() throws Exception {
        try (NetworkFixtureServer target = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.text("target"));
             NetworkFixtureServer server = new NetworkFixtureServer(r -> NetworkFixtureServer.Reply.redirect(302, target.url("/target")))) {
            String token = token(new JSONObject());
            for (String mode : Arrays.asList("manual", "sameOriginNoDowngrade", "follow")) {
                try (Response response = local.newCall(request(token, server.url("/start"), mode, 0)).execute()) {
                    assertEquals(mode.equals("manual") ? 302 : 502, response.code());
                    if (!mode.equals("manual")) assertNotNull(response.header("X-OKVideo-Error"));
                }
                server.take(); assertTrue(target.requests.isEmpty());
            }
        }
    }
    @Test public void redirectPostMethodAndRangeAndStatusArePreserved() throws Exception {
        for (int code : new int[]{302, 307, 308}) {
            try (NetworkFixtureServer server = new NetworkFixtureServer(r -> r.path.equals("/start")
                    ? NetworkFixtureServer.Reply.redirect(code, "/target") : new NetworkFixtureServer.Reply(206, Map.of("Content-Range", "bytes 2-4/10"), "CDE".getBytes(StandardCharsets.UTF_8)))) {
                try (Response response = local.newCall(request(token(new JSONObject()), server.url("/start"), "follow", 10).newBuilder()
                        .header("Range", "bytes=2-4").post(RequestBody.create("payload", MediaType.get("text/plain"))).build()).execute()) {
                    assertEquals(206, response.code()); assertEquals("bytes 2-4/10", response.header("Content-Range")); assertEquals("CDE", response.body().string());
                }
                assertEquals("payload", server.take().body);
                NetworkFixtureServer.Received target = server.take();
                assertEquals(code == 302 ? "GET" : "POST", target.method);
                assertEquals(code == 302 ? "" : "payload", target.body); assertEquals("bytes=2-4", target.headers.get("range"));
            }
        }
    }
    @Test public void upstreamFailureIsNotMisreportedAsRelayFailure() throws Exception {
        for (int code : new int[]{401, 403, 404, 429, 503}) {
            try (NetworkFixtureServer server = new NetworkFixtureServer(r -> new NetworkFixtureServer.Reply(code, Map.of(), "failure".getBytes(StandardCharsets.UTF_8)))) {
                try (Response response = local.newCall(request(token(new JSONObject()), server.url("/status"), "follow", 10)).execute()) {
                    assertEquals(code, response.code()); assertNull(response.header("X-OKVideo-Error")); assertEquals("failure", response.body().string());
                }
                server.take(); assertTrue(server.requests.isEmpty()); // No hidden retries of an action.
            }
        }
    }
    @Test public void selectedDNSFailureDoesNotFallbackAndSecretsAreNotReturned() throws Exception {
        JSONObject dns = new JSONObject().put("doh", new JSONObject().put("url", "https://127.0.0.1:9/dns-query"));
        try (Response response = local.newCall(request(token(dns), "http://localhost:17/private?credential=fixture-secret", "follow", 10)).execute()) {
            assertEquals(502, response.code()); assertEquals("dns", response.header("X-OKVideo-Error"));
            assertFalse(response.headers().toString().contains("fixture-secret")); assertEquals("", response.body().string());
        }
    }
    @Test public void expiredCapabilityCannotUseAnotherConfiguration() throws Exception {
        String token = token(new JSONObject()); SourceNetworkRelay.remove(token);
        try (Response response = local.newCall(request(token, "https://fixture.invalid", "follow", 10)).execute()) {
            assertEquals(502, response.code()); assertEquals("session_expired", response.header("X-OKVideo-Error"));
        }
    }
    @Test public void hostTLSValidationRemainsEnabledAndNoSharedCookieJar() throws Exception {
        SourceNetworkContext source = SourceNetworkRelay.get(token(new JSONObject()));
        OkHttpClient system = new OkHttpClient(), routed = source.client(system);
        assertSame(system.hostnameVerifier(), routed.hostnameVerifier()); assertSame(CookieJar.NO_COOKIES, routed.cookieJar());
        assertTrue(routed.x509TrustManager().getAcceptedIssuers().length > 0);
    }
    @Test public void nativeCookiesStayWithTheirConfigurationAcrossRedirectAndRenewal() throws Exception {
        try (NetworkFixtureServer server = new NetworkFixtureServer(r -> r.path.equals("/login")
                ? new NetworkFixtureServer.Reply(302, Map.of("Location", "/next", "Set-Cookie", "fixture=logged; Path=/; Max-Age=600"), new byte[0])
                : NetworkFixtureServer.Reply.text(r.headers.getOrDefault("cookie", "none")))) {
            String first = token(new JSONObject(), "origin.invalid=127.0.0.1");
            String second = token(new JSONObject(), "origin.invalid=127.0.0.1");
            String options = SourceNetworkRelay.encode(new JSONObject().put("cookies", true).put("redirect", "follow").toString());
            String root = "http://origin.invalid:" + server.port();
            try (Response response = local.newCall(request(first, root + "/login", "follow", 10).newBuilder().header("X-OKVideo-Options", options).build()).execute()) {
                assertEquals("fixture=logged", response.body().string());
            }
            assertNull(server.take().headers.get("cookie")); assertEquals("fixture=logged", server.take().headers.get("cookie"));
            try (Response response = local.newCall(request(second, root + "/next", "follow", 10).newBuilder().header("X-OKVideo-Options", options).build()).execute()) {
                assertEquals("none", response.body().string());
            }
            server.take();
            SourceNetworkContext captured = SourceNetworkRelay.get(first);
            String renewed = SourceNetworkRelay.create(context, new JSONObject().put("configurationID", captured.configurationID)
                    .put("hosts", new JSONArray(captured.hosts)).put("networkPolicy", captured.policy.json())); tokens.add(renewed);
            try (Response response = local.newCall(request(renewed, root + "/next", "follow", 10).newBuilder().header("X-OKVideo-Options", options).build()).execute()) {
                assertEquals("fixture=logged", response.body().string());
            }
            server.take();
            // Node and media explicit-cookie mode must not borrow native cookies.
            try (Response response = local.newCall(request(first, root + "/next", "follow", 10)).execute()) {
                assertEquals("none", response.body().string());
            }
            server.take();
        }
    }
    @Test public void downstreamCancelStopsWaitingUpstreamAndReleasesPolicy() throws Exception {
        try (ServerSocket server = new ServerSocket(0)) {
            CountDownLatch received = new CountDownLatch(1), closed = new CountDownLatch(1);
            ExecutorService worker = Executors.newFixedThreadPool(2);
            Future<?> sender = worker.submit(() -> { try (Socket socket = server.accept()) {
                socket.setSoTimeout(4000);
                BufferedInputStream input = new BufferedInputStream(socket.getInputStream()); BridgeServer.readLine(input); BridgeServer.readHeaders(input);
                received.countDown(); if (input.read() == -1) closed.countDown();
            } catch (Exception error) { throw new RuntimeException(error); } });
            try {
                Call call = local.newCall(request(token(new JSONObject(), "origin.invalid=127.0.0.1"),
                    "http://origin.invalid:"+server.getLocalPort()+"/wait", "follow", 10));
                Future<?> loading = worker.submit(() -> { try (Response response = call.execute()) { fail("Cancelled call completed"); }
                    catch (IOException expected) { } });
                assertTrue(received.await(2, TimeUnit.SECONDS)); call.cancel();
                assertTrue("Relay did not cancel its upstream call", closed.await(2, TimeUnit.SECONDS));
                loading.get(2, TimeUnit.SECONDS); sender.get(2, TimeUnit.SECONDS);
                try (ConfigurationHostPolicy.Lease lease = DexSpiderRegistry.get(context).acquireSourceNetwork("after-cancel", Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM)) { }
            } finally { worker.shutdownNow(); }
        }
    }
    @Test public void aSlowBodyDoesNotHoldGlobalPolicyLease() throws Exception {
        try (ServerSocket server = new ServerSocket(0)) {
            CountDownLatch headers = new CountDownLatch(1), finish = new CountDownLatch(1);
            ExecutorService worker = Executors.newSingleThreadExecutor();
            Future<?> sender = worker.submit(() -> { try (Socket socket = server.accept()) {
                BufferedInputStream input = new BufferedInputStream(socket.getInputStream()); BridgeServer.readLine(input); BridgeServer.readHeaders(input);
                socket.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
                headers.countDown(); finish.await(5, TimeUnit.SECONDS); socket.getOutputStream().write("done".getBytes(StandardCharsets.US_ASCII));
            } catch (Exception error) { throw new RuntimeException(error); } });
            try {
                try (Response response = local.newCall(request(token(headers("first"), "origin.invalid=127.0.0.1"), "http://origin.invalid:"+server.getLocalPort()+"/slow", "follow", 10)).execute()) {
                    assertTrue(headers.await(1, TimeUnit.SECONDS));
                    try (ConfigurationHostPolicy.Lease lease = DexSpiderRegistry.get(context).acquireSourceNetwork("another", Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM)) { }
                    finish.countDown(); assertEquals("done", response.body().string());
                }
                sender.get(2, TimeUnit.SECONDS);
            } finally { finish.countDown(); worker.shutdownNow(); }
        }
    }
}
