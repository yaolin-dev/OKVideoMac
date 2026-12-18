package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

/** Exercises the actual JNI provider, owned HTTP control route and media relay. */
public final class FongMiTimeshiftProviderTest extends TestCase {
    private final OkHttpClient client = new OkHttpClient.Builder().readTimeout(20, TimeUnit.SECONDS).callTimeout(20, TimeUnit.SECONDS).build();

    @Override protected void setUp() throws Exception {
        BridgeServer.start(InstrumentationRegistry.getInstrumentation().getTargetContext());
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (!BridgeServer.listenerReadyForTests() && System.nanoTime() < end) Thread.sleep(20);
        assertTrue(BridgeServer.listenerReadyForTests());
    }

    public void testPrivateProxyRetainsExactOwnerAcrossConfigurationsAndSecuresReturnedMedia() throws Exception {
        String source = "import {Spider,proxyUrl} from 'catvod'; export default class extends Spider {"
                + "init(ext){this.identity=JSON.parse(ext).identity}"
                + "playerContent(){return {parse:0,url:'https://media.invalid/live',timeshift:{start:1,window:60000,url:proxyUrl({kind:'seek',time:'{time}'})}}}"
                + "proxy(p){return [200,'application/json',p.kind==='seek'?JSON.stringify({parse:0,url:proxyUrl({kind:'media',time:p.time}),header:{'X-Timeshift':'owned'}}):this.identity+':'+p.time+':'+p['x-timeshift']]}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject first = payload(server.url("/root.js"), source, "alpha"), second = payload(server.url("/root.js"), source, "beta");
            try {
                String a = template(play(first)), b = template(play(second));
                assertTrue(a.contains(BridgeTimeshiftSessionRegistry.PREFIX));
                JSONObject replay = seek(a, 1234567890123L);
                assertFalse(replay.has("header"));
                assertTrue(replay.getString("url").contains("/proxy/media/"));
                assertEquals("alpha:1234567890123:owned", get(replay.getString("url")));
                assertEquals("beta:0:owned", get(seek(b, 0).getString("url")));
                assertEquals("alpha:3:owned", get(seek(a, 3).getString("url")));
            } finally { destroy(first); destroy(second); }
        }
    }

    public void testPrivateHttpUsesOriginalHostsAndScopedCookiesWithoutMediaHeaders() throws Exception {
        String[] script = {""};
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(200,
                Map.of("Set-Cookie", "refreshed=yes; Path=/"),
                ("{\"parse\":0,\"playUrl\":\"https://media.invalid/\",\"url\":\"replay\",\"format\":\"mp4\",\"header\":{\"X-New\":\"result\"}}")
                        .getBytes(StandardCharsets.UTF_8)));
             NetworkFixtureServer sourceServer = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(script[0]))) {
            String control = "http://timeshift.fixture.invalid:" + endpoint.port() + "/seek?time={time}";
            script[0] = "import {Spider,net} from 'catvod'; export default class extends Spider {"
                    + "init(ext){this.identity=JSON.parse(ext).identity;net.setCookie('" + control.replace("{time}", "0") + "','session='+this.identity+'; Path=/')}"
                    + "action(){return {cookie:net.getCookie('" + control.replace("{time}", "0") + "')}}"
                    + "playerContent(){return {parse:0,url:'https://media.invalid/live',header:{Authorization:'media-only'},timeshift:{start:1,window:60000,url:'" + control + "'}}}}";
            JSONObject a = payload(sourceServer.url("/root.js"), script[0], "alpha").put("hosts", new JSONArray().put("timeshift.fixture.invalid=127.0.0.1"));
            JSONObject b = payload(sourceServer.url("/root.js"), script[0], "beta").put("hosts", new JSONArray().put("timeshift.fixture.invalid=127.0.0.1"));
            try {
                String first = template(play(a)), second = template(play(b));
                com.github.catvod.net.OkHttp.dns().replaceAll(java.util.List.of("timeshift.fixture.invalid=127.0.0.2"));
                // Switch through the policy (not just its underlying DNS map).
                JSONObject other = payload(sourceServer.url("/root.js"), script[0], "unrelated");
                try { invoke(other, "home", new JSONArray().put(true)); } finally { destroy(other); }
                JSONObject result = seek(first, 42);
                assertEquals("https://media.invalid/replay", result.getString("url"));
                assertFalse(result.has("playUrl"));
                assertEquals("result", result.getJSONObject("header").getString("X-New"));
                var request = endpoint.take();
                assertEquals("/seek?time=42", request.path);
                assertEquals("session=alpha", request.headers.get("cookie"));
                assertNull(request.headers.get("authorization"));
                seek(second, 0);
                assertEquals("session=beta", endpoint.take().headers.get("cookie"));
                assertEquals("session=alpha; refreshed=yes", ((JSONObject) invoke(a, "action", new JSONArray().put(""))).getString("cookie"));
            } finally { destroy(a); destroy(b); }
        }
    }

    public void testPrivateSeekDoesNotExposeSharedProxyLease() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer gate = new NetworkFixtureServer(request -> {
            try { release.await(5, TimeUnit.SECONDS); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            return NetworkFixtureServer.Reply.text("ready");
        })) {
            String source = "import {Spider,proxyUrl,net} from 'catvod'; export default class extends Spider {"
                    + "playerContent(){return {parse:0,url:'https://media.invalid/live',timeshift:{start:1,window:60000,url:proxyUrl({kind:'seek',time:'{time}'})}}}"
                    + "async proxy(p){if(p.kind==='seek')await net.req('" + gate.url("/gate") + "');"
                    + "return [200,'application/json',JSON.stringify({url:'https://media.invalid/replay'})]}}";
            try (NetworkFixtureServer sourceServer = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
                JSONObject payload = payload(sourceServer.url("/root.js"), source, "owned");
                var pool = Executors.newSingleThreadExecutor();
                try {
                    String cap = template(play(payload));
                    var pending = pool.submit(() -> seek(cap, 1));
                    gate.take();
                    assertStatus(410, "http://127.0.0.1:" + FongMiCompatProxyServer.port() + "/proxy?do=js&siteKey=timeshift-site&kind=unexpected");
                    release.countDown();
                    assertEquals("https://media.invalid/replay", pending.get(3, TimeUnit.SECONDS).getString("url"));
                } finally { release.countDown(); pool.shutdownNow(); destroy(payload); }
            }
        }
    }

    public void testExpiredEpochAndTtlFailWithoutReachingEndpoint() throws Exception {
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("{}"))) {
            var owner = owner();
            String first = secure(endpoint.url("/seek?time={time}"), owner);
            BridgeTimeshiftSessionRegistry.Session session = BridgeTimeshiftSessionRegistry.get(id(first));
            assertNotNull(session);
            session.expiresAt = 0;
            assertStatus(410, first.replace("{time}", "0"));
            String second = secure(endpoint.url("/seek?time={time}"), owner);
            ProviderMediaEpoch.advance(owner.jarKey);
            assertStatus(410, second.replace("{time}", "0"));
            assertTrue(endpoint.requests.isEmpty());
        }
    }

    public void testCapabilityCannotBeReboundToAnotherOwnerOrRecursivelyWrapped() throws Exception {
        var owner = owner();
        String cap = secure("http://127.0.0.1:19090/seek?time={time}", owner);
        assertEquals(cap, secure(cap, owner));
        try { secure(cap, owner()); fail("A different owner reused a control capability"); }
        catch (IllegalStateException expected) { }
        ProviderMediaEpoch.advance(owner.jarKey);
        try { secure(cap, owner); fail("An expired capability was wrapped recursively"); }
        catch (IllegalStateException expected) { }
    }

    public void testMalformedTimeAndExtraParametersNeverReachEndpoint() throws Exception {
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("{}"))) {
            String cap = secure(endpoint.url("/seek?time={time}"), owner());
            for (String time : new String[]{"-1", "x", "9223372036854775808", "1&url=http://other.invalid", ""}) {
                assertStatus(400, cap.replace("{time}", time));
            }
            assertTrue(endpoint.requests.isEmpty());
        }
    }

    public void testOversizedAndInvalidResultsAreRejected() throws Exception {
        for (String body : new String[]{" ".repeat(BridgeTimeshiftSessionRegistry.MAX_BYTES + 1), "not json", "{}",
                "{\"url\":\"https://media.invalid/a\",\"parse\":1}", "{\"url\":\"https://media.invalid/a\",\"jx\":1}",
                "{\"url\":\"https://media.invalid/a\",\"msg\":\"failed\"}"}) {
            try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(
                    200, Map.of(), body.getBytes(StandardCharsets.UTF_8), true))) {
                assertStatus(502, secure(endpoint.url("/seek?time={time}"), owner()).replace("{time}", "0"));
            }
        }
    }

    public void testSupersedingSeekCancelsPendingHttpAndOnlyLatestResultSurvives() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> {
            if (request.path.endsWith("=1")) try { release.await(5, TimeUnit.SECONDS); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            return new NetworkFixtureServer.Reply(200, Map.of(), "{\"parse\":0,\"url\":\"https://media.invalid/latest\"}".getBytes(StandardCharsets.UTF_8), true);
        })) {
            String cap = secure(endpoint.url("/seek?time={time}"), owner());
            var pool = Executors.newFixedThreadPool(2);
            try {
                var old = pool.submit(() -> { try (Response response = response(cap.replace("{time}", "1"))) { return response.code(); } });
                endpoint.take();
                var current = pool.submit(() -> seek(cap, 2));
                assertEquals(502, (int) old.get(3, TimeUnit.SECONDS));
                release.countDown();
                assertEquals("https://media.invalid/latest", current.get(5, TimeUnit.SECONDS).getString("url"));
                assertEquals("/seek?time=2", endpoint.take().path);
            } finally { release.countDown(); pool.shutdownNow(); }
        }
    }

    public void testClientDisconnectCancelsOwnedRequestBeforeDeadline() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> {
            try { release.await(5, TimeUnit.SECONDS); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            return new NetworkFixtureServer.Reply(200, Map.of(), new byte[0], true);
        })) {
            String cap = secure(endpoint.url("/seek?time={time}"), owner());
            var call = client.newCall(new Request.Builder().url(cap.replace("{time}", "0")).build());
            var pool = Executors.newSingleThreadExecutor();
            try {
                var pending = pool.submit(() -> { try (Response ignored = call.execute()) { } catch (java.io.IOException expected) { } });
                endpoint.take();
                var session = BridgeTimeshiftSessionRegistry.get(id(cap));
                assertNotNull(session.active);
                call.cancel();
                pending.get(2, TimeUnit.SECONDS);
                long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
                while (session.active != null && System.nanoTime() < end) Thread.sleep(20);
                assertNull("Disconnect must retire the control operation", session.active);
            } finally { release.countDown(); pool.shutdownNow(); }
        }
    }

    public void testSameConfigurationCallbackBypassesQueuedConfigurationSwitch() throws Exception {
        ConfigurationHostPolicy policy = new ConfigurationHostPolicy(hosts -> { });
        var pool = Executors.newFixedThreadPool(2);
        try (var held = policy.acquire("first", java.util.List.of())) {
            CountDownLatch started = new CountDownLatch(1);
            var other = pool.submit(() -> { started.countDown(); try (var lease = policy.acquire("other", java.util.List.of())) { return true; } });
            assertTrue(started.await(1, TimeUnit.SECONDS));
            Thread.sleep(100);
            var callback = pool.submit(() -> { try (var lease = policy.acquire("first", java.util.List.of())) { return true; } });
            assertTrue(callback.get(2, TimeUnit.SECONDS));
            assertFalse(other.isDone());
        } finally { pool.shutdownNow(); }
    }

    public void testInFlightEpochChangeDiscardsReturnedMedia() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> {
            try { release.await(5, TimeUnit.SECONDS); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            return new NetworkFixtureServer.Reply(200, Map.of(), "{\"url\":\"http://127.0.0.1:19090/media\"}".getBytes(StandardCharsets.UTF_8), true);
        })) {
            var owner = owner();
            String cap = secure(endpoint.url("/seek?time={time}"), owner);
            var pool = Executors.newSingleThreadExecutor();
            try {
                var pending = pool.submit(() -> { try (Response reply = response(cap.replace("{time}", "1"))) { return reply.code(); } });
                endpoint.take();
                ProviderMediaEpoch.advance(owner.jarKey);
                release.countDown();
                assertEquals(502, (int) pending.get(3, TimeUnit.SECONDS));
                assertStatus(410, cap.replace("{time}", "0"));
            } finally { release.countDown(); pool.shutdownNow(); }
        }
    }

    public void testStalledEndpointHasAnAbsoluteDeadline() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        try (NetworkFixtureServer endpoint = new NetworkFixtureServer(request -> {
            try { release.await(25, TimeUnit.SECONDS); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            return new NetworkFixtureServer.Reply(200, Map.of(), new byte[0], true);
        })) {
            String cap = secure(endpoint.url("/seek?time={time}"), owner());
            long start = System.nanoTime();
            try (Response reply = response(cap.replace("{time}", "1"))) {
                assertTrue(reply.code() == 502 || reply.code() == 504);
                long elapsed = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start);
                assertTrue("The bounded request ended too early: " + elapsed, elapsed >= 14_000);
                assertTrue("The bounded request exceeded its deadline: " + elapsed, elapsed < 18_000);
                assertNull(BridgeTimeshiftSessionRegistry.get(id(cap)).active);
            } finally { release.countDown(); }
        }
    }

    public void testOwnerCapturesImmutableHostsAndInteractiveMutationIsRejected() throws Exception {
        String interaction = UUID.randomUUID().toString();
        JSONArray hosts = new JSONArray().put("one.invalid=127.0.0.1");
        JSONObject payload = new JSONObject().put("providerOwnerID", UUID.randomUUID().toString())
                .put("configurationID", UUID.randomUUID().toString()).put("siteKey", "site")
                .put("interactionID", interaction).put("hosts", hosts);
        try {
            var bound = BridgeProviderOwnerRegistry.bind(payload, "jar");
            hosts.put("two.invalid=127.0.0.2");
            assertEquals(java.util.List.of("one.invalid=127.0.0.1"), bound.hosts);
            try { BridgeProviderOwnerRegistry.bind(payload, "jar"); fail("Interactive DNS context changed"); }
            catch (IllegalStateException expected) { assertEquals("Provider owner hosts mismatch", expected.getMessage()); }
            payload.put("hosts", new JSONArray().put("one.invalid=127.0.0.1"));
            assertSame(bound, BridgeProviderOwnerRegistry.bind(payload, "jar"));
            try { BridgeProviderOwnerRegistry.bind(payload, "another-jar"); fail("Interactive artifact changed"); }
            catch (IllegalStateException expected) { assertEquals("Provider owner jar mismatch", expected.getMessage()); }
        } finally { BridgeProviderOwnerRegistry.releaseInteraction(interaction); }
    }

    public void testIpv6LoopbackMediaAlsoReceivesOwnedCapability() throws Exception {
        int proxyPort = FongMiCompatProxyServer.ensureStarted(InstrumentationRegistry.getInstrumentation().getTargetContext());
        assertNotNull(BridgeServer.providerProxyURI("http://[::1]:" + proxyPort + "/proxy?do=js&siteKey=timeshift-site"));
        var owner = owner();
        JSONObject result = new JSONObject().put("url", "http://[::1]:19090/media");
        BridgeMediaSessionRegistry.securePlaybackResult(result, false, null, owner);
        assertTrue(result.getString("url").contains("/proxy/media/"));
        assertTrue(owner.sameOwner(BridgeMediaSessionRegistry.get(result.getString("mediaSessionID")).owner));
    }

    private static BridgeProviderOwnerRegistry.Binding owner() {
        return new BridgeProviderOwnerRegistry.Binding(UUID.randomUUID().toString(), UUID.randomUUID().toString(), "site", "", UUID.randomUUID().toString());
    }
    private static String secure(String template, BridgeProviderOwnerRegistry.Binding owner) throws Exception {
        JSONObject result = new JSONObject().put("url", "https://media.invalid/live").put("timeshift", new JSONObject().put("url", template).put("start", 1).put("window", 60000));
        BridgeMediaSessionRegistry.securePlaybackResult(result, false, null, owner);
        return template(result);
    }
    private static String template(JSONObject result) throws Exception { return result.getJSONObject("timeshift").getString("url"); }
    private static String id(String template) { return java.net.URI.create(template.replace("{time}", "0")).getPath().substring(BridgeTimeshiftSessionRegistry.PREFIX.length()); }
    private Response response(String url) throws Exception { return client.newCall(new Request.Builder().url(url).build()).execute(); }
    private String get(String url) throws Exception { try (Response reply = response(url)) { assertEquals(200, reply.code()); return reply.body().string(); } }
    private JSONObject seek(String template, long time) throws Exception { return new JSONObject(get(template.replace("{time}", Long.toString(time)))); }
    private void assertStatus(int code, String url) throws Exception { try (Response reply = response(url)) { assertEquals(code, reply.code()); } }
    private static JSONObject payload(String url, String source, String identity) throws Exception {
        return new JSONObject().put("configurationID", UUID.randomUUID().toString()).put("siteKey", "timeshift-site")
                .put("providerOwnerID", UUID.randomUUID().toString()).put("api", url).put("ext", new JSONObject().put("identity", identity).toString())
                .put("hosts", new JSONArray()).put("jarURL", "").put("jarMD5", "").put("javaScript", new JSONObject().put("schema", 1).put("rootURL", url)
                        .put("modules", new JSONArray().put(new JSONObject().put("url", url).put("sha256", BridgeJavaScriptDescriptor.sha256(source.getBytes(StandardCharsets.UTF_8))))));
    }
    private static Object invoke(JSONObject payload, String method, JSONArray args) throws Exception {
        return DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext()).invoke(new JSONObject(payload.toString()).put("method", method).put("arguments", args));
    }
    private static JSONObject play(JSONObject payload) throws Exception { return (JSONObject) invoke(payload, "play", new JSONArray().put("line").put("episode").put(new JSONArray())); }
    private static void destroy(JSONObject payload) throws Exception { invoke(payload, "destroy", new JSONArray()); }
}
