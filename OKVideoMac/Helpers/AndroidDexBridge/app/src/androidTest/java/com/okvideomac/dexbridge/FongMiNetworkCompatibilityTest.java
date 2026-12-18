package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.bean.Doh;
import com.github.catvod.bean.Proxy;
import com.github.catvod.net.Net;
import com.github.catvod.net.NetOptions;
import com.github.catvod.net.OkDns;
import com.github.catvod.net.OkHttp;
import com.github.catvod.utils.Auth;
import com.google.gson.JsonParser;
import junit.framework.TestCase;
import java.io.ByteArrayOutputStream;
import java.net.ProtocolException;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.zip.Deflater;
import java.util.zip.DeflaterOutputStream;
import okhttp3.MediaType;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

public final class FongMiNetworkCompatibilityTest extends TestCase {
    @Override protected void setUp() {
        OkHttp.selector().clear();
        OkHttp.authInterceptor().clear();
        OkHttp.requestInterceptor().clear();
        OkHttp.responseInterceptor().clear();
        OkHttp.dns().clear();
    }

    @Override protected void tearDown() { setUp(); }

    public void testRedirectMethodsAndBodyReplay() throws Exception {
        for (int code : new int[]{301, 302, 303, 307, 308}) {
            try (NetworkFixtureServer server = new NetworkFixtureServer(request -> request.path.equals("/start")
                    ? NetworkFixtureServer.Reply.redirect(code, "/target") : NetworkFixtureServer.Reply.text("done"))) {
                Request request = new Request.Builder().url(server.url("/start"))
                        .post(RequestBody.create("payload", MediaType.get("text/plain"))).build();
                try (Response response = OkHttp.client().newCall(request).execute()) {
                    assertEquals("done", response.body().string());
                    assertNotNull(response.priorResponse());
                    assertEquals(code, response.priorResponse().code());
                }
                assertEquals("POST", server.take().method);
                NetworkFixtureServer.Received redirected = server.take();
                boolean preserve = code == 307 || code == 308;
                assertEquals(preserve ? "POST" : "GET", redirected.method);
                assertEquals(preserve ? "payload" : "", redirected.body);
                assertEquals(preserve ? "text/plain; charset=utf-8" : null, redirected.headers.get("content-type"));
            }
        }
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.redirect(307, "/target"))) {
            RequestBody once = new RequestBody() {
                @Override public MediaType contentType() { return MediaType.get("text/plain"); }
                @Override public long contentLength() { return 7; }
                @Override public boolean isOneShot() { return true; }
                @Override public void writeTo(okio.BufferedSink sink) throws java.io.IOException { sink.writeUtf8("payload"); }
            };
            try (Response response = OkHttp.client().newCall(new Request.Builder().url(server.url("/start")).post(once).build()).execute()) {
                assertEquals(307, response.code());
                assertNull(response.priorResponse());
            }
            assertEquals("payload", server.take().body);
            assertTrue(server.requests.isEmpty());
        }
    }

    public void testNoRedirectAndBoundedRedirectLoop() throws Exception {
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.redirect(302, "/loop"))) {
            try (Response response = OkHttp.noRedirect(3000).newCall(new Request.Builder().url(server.url("/loop")).build()).execute()) {
                assertEquals(302, response.code());
                assertNull(response.priorResponse());
            }
            server.take();
            try (Net net = new Net()) {
                Net.Result response = net.request(server.url("/loop"), NetOptions.from("{\"redirect\":0}"));
                assertEquals(302, response.code);
            }
            server.take();
            try (Response ignored = OkHttp.client(3000).newCall(new Request.Builder().url(server.url("/loop")).build()).execute()) {
                fail("Redirect loop must fail");
            } catch (ProtocolException expected) { assertTrue(expected.getMessage().contains("21")); }
            assertEquals(21, server.requests.size());
        }
    }

    public void testAuthorizationIsRemovedAcrossOriginsAndExplicitHeaderWins() throws Exception {
        try (NetworkFixtureServer target = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("target"));
             NetworkFixtureServer source = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.redirect(302, target.url("/target")))) {
            String authorization = "Basic Zml4dHVyZTpwYXNz";
            Auth.Context auth = Auth.capture(source.url("/start"), Map.of("Authorization", authorization), source.url("/start"), authorization);
            assertNotNull(auth);
            try (Response response = OkHttp.player(auth).newCall(new Request.Builder().url(source.url("/start")).build()).execute()) {
                assertEquals("target", response.body().string());
            }
            assertEquals(authorization, source.take().headers.get("authorization"));
            assertNull(target.take().headers.get("authorization"));
            try (Response ignored = OkHttp.player(auth).newCall(new Request.Builder().url(source.url("/start")).header("Authorization", "Bearer explicit-fixture").build()).execute()) { }
            assertEquals("Bearer explicit-fixture", source.take().headers.get("authorization"));
            assertNull(target.take().headers.get("authorization"));
        }
    }

    public void testScopedAuthDoesNotInheritProcessTokenOrCredentials() throws Exception {
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("ok"))) {
            try (Response ignored = OkHttp.newCall(server.url("/?auth=legacy-fixture")).execute()) { }
            server.take();
            try (Response ignored = OkHttp.newCall(server.url("/scoped"), Map.of(), Auth.Context.NONE).execute()) { }
            assertEquals("/scoped", server.take().path);
            try (Response ignored = OkHttp.newCall(server.url("/explicit"), Map.of("Authorization", "Bearer fixture")).execute()) { }
            assertEquals("/explicit", server.take().path);
        }
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(401, Map.of("WWW-Authenticate", "Basic realm=fixture"), new byte[0]))) {
            try (Response ignored = OkHttp.newCall(server.url("/seed").replace("http://", "http://fixture:password@")).execute()) { }
            server.requests.clear();
            try (Response response = OkHttp.newCall(server.url("/scoped"), Map.of(), Auth.Context.NONE).execute()) { assertEquals(401, response.code()); }
            assertNull(server.take().headers.get("authorization"));
            assertTrue(server.requests.isEmpty());
        }
    }

    public void testProxyRuleInheritanceAndReplacementForNetRequests() throws Exception {
        try (NetworkFixtureServer second = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("second"));
             NetworkFixtureServer first = new NetworkFixtureServer(request -> {
                 if (request.path.contains("origin.invalid")) return NetworkFixtureServer.Reply.redirect(302, "http://inherited.invalid/next");
                 return NetworkFixtureServer.Reply.redirect(302, "http://different.invalid/final");
             })) {
            OkHttp.selector().addAll(Proxy.arrayFrom(JsonParser.parseString("["
                    + "{\"hosts\":[\"origin.invalid\"],\"urls\":[\"http://127.0.0.1:"+first.port()+"\"]},"
                    + "{\"hosts\":[\"different.invalid\"],\"urls\":[\"http://127.0.0.1:"+second.port()+"\"]}]")));
            try (Net net = new Net()) { assertEquals("second", net.get("http://origin.invalid/start")); }
            assertEquals("http://origin.invalid/start", first.take().path);
            assertEquals("http://inherited.invalid/next", first.take().path);
            assertEquals("http://different.invalid/final", second.take().path);
        }
    }

    public void testProxyCredentialsAreNotReusedForAnotherRule() throws Exception {
        try (NetworkFixtureServer second = new NetworkFixtureServer(request -> request.headers.containsKey("proxy-authorization")
                    ? NetworkFixtureServer.Reply.text("authenticated")
                    : new NetworkFixtureServer.Reply(407, Map.of("Proxy-Authenticate", "Basic realm=second"), new byte[0]));
             NetworkFixtureServer first = new NetworkFixtureServer(request -> request.headers.containsKey("proxy-authorization")
                    ? NetworkFixtureServer.Reply.redirect(302, "http://different.invalid/final")
                    : new NetworkFixtureServer.Reply(407, Map.of("Proxy-Authenticate", "Basic realm=first"), new byte[0]))) {
            OkHttp.selector().addAll(Proxy.arrayFrom(JsonParser.parseString("["
                    + "{\"hosts\":[\"origin.invalid\"],\"urls\":[\"http://first:one@127.0.0.1:"+first.port()+"\"]},"
                    + "{\"hosts\":[\"different.invalid\"],\"urls\":[\"http://second:two@127.0.0.1:"+second.port()+"\"]}]")));
            try (Net net = new Net()) { assertEquals("authenticated", net.get("http://origin.invalid/start")); }
            assertNull(first.take().headers.get("proxy-authorization"));
            assertEquals(okhttp3.Credentials.basic("first", "one"), first.take().headers.get("proxy-authorization"));
            assertNull(second.take().headers.get("proxy-authorization"));
            assertEquals(okhttp3.Credentials.basic("second", "two"), second.take().headers.get("proxy-authorization"));
        }
        OkHttp.selector().clear();
        try (NetworkFixtureServer proxy = new NetworkFixtureServer(request -> request.headers.containsKey("proxy-authorization")
                ? NetworkFixtureServer.Reply.text("explicit proxy")
                : new NetworkFixtureServer.Reply(407, Map.of("Proxy-Authenticate", "Basic realm=endpoint"), new byte[0]))) {
            OkHttp.selector().addAll(Proxy.arrayFrom(JsonParser.parseString("[{\"hosts\":[\"origin.invalid\"],\"urls\":["
                    + "\"http://wrong:port@127.0.0.1:9\",\"http://right:port@127.0.0.1:"+proxy.port()+"\"]}]")));
            var client = OkHttp.client().newBuilder().proxy(new java.net.Proxy(java.net.Proxy.Type.HTTP,
                    new java.net.InetSocketAddress("127.0.0.1", proxy.port()))).build();
            try (Response response = client.newCall(new Request.Builder().url("http://origin.invalid/endpoint").build()).execute()) {
                assertEquals("explicit proxy", response.body().string());
            }
            assertNull(proxy.take().headers.get("proxy-authorization"));
            assertEquals(okhttp3.Credentials.basic("right", "port"), proxy.take().headers.get("proxy-authorization"));
        }
    }

    public void testSocksAuthenticationRecoversAfterClearAndMatchesPort() throws Exception {
        OkHttp.selector().addAll(Proxy.arrayFrom(JsonParser.parseString("[{\"hosts\":[\"origin.invalid\"],\"urls\":["
                + "\"socks://first:one@127.0.0.1:19080\",\"socks://second:two@127.0.0.1:19081\"]}]")));
        var first = java.net.Authenticator.requestPasswordAuthentication("127.0.0.1", null, 19080, "SOCKS5", "fixture", null);
        var second = java.net.Authenticator.requestPasswordAuthentication("127.0.0.1", null, 19081, "SOCKS5", "fixture", null);
        assertNotNull(first); assertNotNull(second);
        assertEquals("first", first.getUserName()); assertEquals("one", new String(first.getPassword()));
        assertEquals("second", second.getUserName()); assertEquals("two", new String(second.getPassword()));
        assertNull(java.net.Authenticator.requestPasswordAuthentication("127.0.0.1", null, 19082, "SOCKS5", "fixture", null));
        assertNull(java.net.Authenticator.requestPasswordAuthentication("127.0.0.1", null, 19080, "http", "fixture", null));
        OkHttp.selector().clear();
        assertNull(java.net.Authenticator.requestPasswordAuthentication("127.0.0.1", null, 19080, "SOCKS5", "fixture", null));
    }

    public void testDeflateRawAndZlibBodiesAndHeaders() throws Exception {
        String text = "中文 compressed fixture 😀";
        for (boolean raw : new boolean[]{false, true}) {
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            Deflater deflater = new Deflater(Deflater.DEFAULT_COMPRESSION, raw);
            try (DeflaterOutputStream compressed = new DeflaterOutputStream(output, deflater)) { compressed.write(text.getBytes(StandardCharsets.UTF_8)); }
            finally { deflater.end(); }
            try (NetworkFixtureServer server = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(200, Map.of("Content-Encoding", "deflate"), output.toByteArray()));
                 Response response = OkHttp.newCall(server.url("/compressed")).execute()) {
                assertNull(response.header("Content-Encoding"));
                assertNull(response.header("Content-Length"));
                assertEquals(-1L, response.body().contentLength());
                assertEquals(text, response.body().string());
            }
        }
    }

    public void testLazyDohAndAtomicHostsReplacement() throws Exception {
        OkDns dns = new OkDns();
        AtomicInteger supplied = new AtomicInteger();
        dns.setDoh(() -> { supplied.incrementAndGet(); return new Doh().url(""); });
        dns.replaceAll(List.of("fixture.invalid=127.0.0.1"));
        var pool = Executors.newFixedThreadPool(4);
        try {
            var pending = new java.util.ArrayList<java.util.concurrent.Future<?>>();
            for (int i = 0; i < 12; i++) pending.add(pool.submit(() -> {
                try { assertEquals("127.0.0.1", dns.lookup("fixture.invalid").get(0).getHostAddress()); }
                catch (Exception error) { throw new AssertionError(error); }
            }));
            for (var future : pending) future.get(5, TimeUnit.SECONDS);
            assertEquals(1, supplied.get());
            dns.setDoh(new Doh().url("https://unused.invalid/dns-query"));
            dns.setDoh(new Doh().url(""));
            dns.replaceAll(List.of("fixture.invalid=127.0.0.2"));
            assertEquals("127.0.0.2", dns.lookup("fixture.invalid").get(0).getHostAddress());
        } finally { pool.shutdownNow(); }
    }

    public void testCookiesPersistWithDomainPathExpiryAndScopeIsolation() throws Exception {
        var context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        String key = UUID.randomUUID()+"/config-A/artifact-A/site";
        BridgeSiteCookies cookies = new BridgeSiteCookies(context, key);
        assertTrue(cookies.setCookie("https://one.fixture.invalid/login", "session=one; Path=/"));
        assertTrue(cookies.setCookie("https://one.fixture.invalid/login", "saved=value; Max-Age=3600; Secure; HttpOnly; Path=/private"));
        assertTrue(cookies.setCookie("https://one.fixture.invalid/login", "shared=domain; Domain=fixture.invalid; Max-Age=3600; Path=/"));
        assertFalse(cookies.setCookie("https://one.fixture.invalid", "bad=no; Domain=unrelated.invalid"));
        assertEquals("saved=value; session=one; shared=domain", cookies.getCookie("https://one.fixture.invalid/private/page"));
        assertEquals("session=one; shared=domain", cookies.getCookie("http://one.fixture.invalid/private/page"));
        assertEquals("shared=domain", cookies.getCookie("https://two.fixture.invalid/"));
        assertEquals("session=one; shared=domain", cookies.getCookie("https://one.fixture.invalid/private-other"));
        BridgeSiteCookies reopened = new BridgeSiteCookies(context, key);
        assertEquals("saved=value; shared=domain", reopened.getCookie("https://one.fixture.invalid/private/page"));
        for (String other : new String[]{"config-B/artifact-A/site", "config-A/artifact-B/site", "config-A/artifact-A/another"}) {
            assertEquals("", new BridgeSiteCookies(context, key + other).getCookie("https://one.fixture.invalid/private/page"));
        }
        assertTrue(reopened.setCookie("https://one.fixture.invalid/private", "saved=deleted; Max-Age=0; Path=/private"));
        assertEquals("shared=domain", new BridgeSiteCookies(context, key).getCookie("https://one.fixture.invalid/private/page"));
    }

    public void testCookieSessionRedirectAndNetworkOwnerCancellation() throws Exception {
        var context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        BridgeSiteCookies cookies = new BridgeSiteCookies(context, UUID.randomUUID().toString());
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> request.path.equals("/set")
                ? new NetworkFixtureServer.Reply(302, Map.of("Location", "/target", "Set-Cookie", "fixture=accepted; Path=/; Max-Age=60"), new byte[0])
                : NetworkFixtureServer.Reply.text("done")); Net net = new Net(cookies)) {
            assertEquals("done", new String(net.request(server.url("/set"), NetOptions.from("{\"cookie\":true}")).body, StandardCharsets.UTF_8));
            server.take();
            assertEquals("fixture=accepted", server.take().headers.get("cookie"));
            try (Net session = net.session()) {
                assertEquals("", session.getCookie(server.url("/")));
                assertTrue(session.setCookie(server.url("/"), "child=isolated; Path=/"));
                assertEquals("fixture=accepted", net.getCookie(server.url("/")));
                assertEquals("child=isolated", session.getCookie(server.url("/")));
            }
        }
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> {
            try { release.await(4, TimeUnit.SECONDS); } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
            return NetworkFixtureServer.Reply.text("late");
        }); Net net = new Net()) {
            var pending = net.requestAsync(server.url("/pending"), NetOptions.from("{\"timeout\":30000}"));
            server.take();
            net.close();
            try { Net.Result result = pending.get(2, TimeUnit.SECONDS); assertNotNull(result.error); }
            catch (java.util.concurrent.CancellationException expected) { }
        } finally { release.countDown(); }
    }
}
