package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.fongmi.chaquo.Loader;
import com.fongmi.chaquo.Spider;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

/** Exercises HTTP -> pinned descriptor -> registry -> real CPython. */
public final class FongMiPythonProviderTest extends TestCase {
    public void testRealtimeSubscriptionUsesRealRuntimeAndStopsExactlyOnce() throws Exception {
        String source = "from base.spider import Spider as Base\nclass Spider(Base):\n    def danmaku(self, id, emit):\n        emit({'text': id})\n        def stop():\n            self.closed = getattr(self, 'closed', 0) + 1\n            emit({'text':'late'})\n        return stop\n    def action(self, action):\n        return {'closed': getattr(self, 'closed', 0)}\n";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
            String token = UUID.randomUUID().toString();
            try {
                invoke(payload, "danmakuOpen", new JSONArray().put(token).put("spider://same-site/a%2Fb%3F中"));
                JSONObject event = LiveDanmakuRegistryTest.awaitEvents(() -> (JSONObject) invoke(payload, "danmakuPoll", new JSONArray().put(token)));
                assertEquals("a/b?中", event.getJSONArray("events").getJSONObject(0).getString("text"));
                invoke(payload, "danmakuClose", new JSONArray().put(token));
                invoke(payload, "danmakuClose", new JSONArray().put(token));
                assertEquals(1, action(payload, "").getInt("closed"));
                JSONObject ended = (JSONObject) invoke(payload, "danmakuPoll", new JSONArray().put(token));
                assertTrue(ended.getBoolean("closed")); assertEquals(0, ended.getJSONArray("events").length());
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testLiveDocumentsRemainCompleteThroughRealRuntime() throws Exception {
        String source = "from base.spider import Spider as Base\nclass Spider(Base):\n    def liveContent(self, url):\n        return url\n";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
            try {
                for (String document : new String[]{"国内,#genre#\n一,https://media.invalid/one\n二,https://media.invalid/two",
                        "#EXTM3U\n#EXTINF:-1,频道\nhttps://media.invalid/live\n",
                        "[{\"name\":\"Live\",\"channel\":[]}]"}) {
                    assertEquals(document, invoke(payload, "live", new JSONArray().put(document)));
                }
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testDescriptorAndChangedRootAreRejectedBeforeExecution() throws Exception {
        for (JSONObject invalid : new JSONObject[]{descriptor("file:///root.py", ""),
                descriptor("https://fixture.invalid/root.py", "").put("schema", 2),
                descriptor("https://fixture.invalid/root.py", "").put("sha256", "invalid")}) {
            try { new BridgePythonDescriptor(invalid); fail("Invalid descriptor accepted"); }
            catch (IllegalArgumentException expected) { }
        }
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text("raise Exception('EXECUTED')"))) {
            JSONObject payload = payload(server.url("/root.py"), "from base.spider import Spider", UUID.randomUUID().toString());
            try { invoke(payload, "home", new JSONArray().put(true)); fail("Changed script executed"); }
            catch (Exception error) { assertTrue(messages(error).contains("changed after inspection")); }
            assertEquals(1, server.requests.size());
        }
    }

    public void testDependenciesPublicSiteKeyAndConfigurationStorageIsolation() throws Exception {
        String source = """
                from base.spider import Spider as Base
                class Spider(Base):
                    def init(self, extend=''):
                        self.local.set('init', (self.local.get('init') or 0) + 1)
                    def action(self, action):
                        from .helper import value
                        if action:
                            self.local.set('value', action)
                            self.net.setCookie('https://cookie.invalid/', 'session='+action+'; Max-Age=3600; Secure')
                        return {'site':self.siteKey, 'value':self.local.get('value'), 'init':self.local.get('init'),
                            'dependency':value, 'cookie':self.net.getCookie('https://cookie.invalid/'), 'ua':self.net.getUserAgent()}
                """;
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(
                request.path.equals("/root.py") ? source : "value = 'dependency'"))) {
            JSONObject first = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
            JSONObject second = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
            try {
                JSONObject value = action(first, "alpha");
                assertEquals("same-site", value.getString("site"));
                assertEquals("dependency", value.getString("dependency"));
                assertEquals("alpha", value.getString("value"));
                assertEquals(BridgeConfigurationWebView.userAgent(InstrumentationRegistry.getInstrumentation().getTargetContext()), value.getString("ua"));
                assertTrue(value.getString("ua").contains("Mozilla/5.0"));
                assertEquals(1, value.getInt("init"));
                JSONObject other = action(second, "");
                assertTrue(other.isNull("value")); assertEquals("", other.getString("cookie"));
                invoke(first, "destroy", new JSONArray());
                JSONObject reopened = action(first, "");
                assertEquals("alpha", reopened.getString("value"));
                assertEquals("session=alpha", reopened.getString("cookie"));
                assertEquals(2, reopened.getInt("init"));
                assertEquals(6, server.requests.size());
            } finally { invoke(first, "destroy", new JSONArray()); invoke(second, "destroy", new JSONArray()); }
        }
    }

    public void testMissingDependencyAndOversizedSourceFailWithoutFallback() throws Exception {
        byte[] oversized = new byte[5 * 1024 * 1024 + 1];
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(
                request.path.equals("/missing.py") ? 404 : 200, Map.of(), request.path.equals("/missing.py") ? new byte[0] : oversized, true))) {
            BridgePythonSources sources = new BridgePythonSources(new BridgePythonDescriptor(descriptor(server.url("/root.py"), "")),
                    new OkHttpClient(), new BridgeSiteCookies(InstrumentationRegistry.getInstrumentation().getTargetContext(), UUID.randomUUID().toString()));
            assertNull(sources.read(server.url("/missing.py")));
            try { sources.read(server.url("/root.py")); fail("Oversized source accepted"); }
            catch (IllegalStateException error) { assertTrue(messages(error).contains("5 MiB")); }
            sources.close();
            try { sources.read(server.url("/other.py")); fail("Closed source owner accepted work"); }
            catch (IllegalStateException error) { assertTrue(messages(error).contains("closed")); }
        }
    }

    public void testTimeoutAndExternalCancellationStopPurePythonLoops() throws Exception {
        String source = """
                from base.spider import Spider as Base
                class Spider(Base):
                    def action(self, action):
                        if action == 'loop':
                            while True:
                                pass
                        return {'ready':True}
                """;
        Spider spider = new Loader().spider(source, UUID.randomUUID().toString(), null, () -> "fixture");
        spider.init(InstrumentationRegistry.getInstrumentation().getTargetContext(), "");
        try {
            spider.setCallTimeout(50);
            long start = System.nanoTime();
            try { spider.action("loop"); fail("Unbounded Python loop accepted"); }
            catch (Exception error) { assertTrue(messages(error).contains("timed out")); }
            assertTrue(TimeUnit.NANOSECONDS.toSeconds(System.nanoTime()-start) < 3);
            spider.setCallTimeout(45000);
            CountDownLatch entered = new CountDownLatch(1), finished = new CountDownLatch(1);
            AtomicReference<Throwable> failure = new AtomicReference<>();
            Thread worker = new Thread(() -> {
                entered.countDown();
                try { spider.action("loop"); } catch (Throwable error) { failure.set(error); }
                finally { finished.countDown(); }
            }, "Python cancellation fixture");
            worker.setDaemon(true); worker.start();
            assertTrue(entered.await(1, TimeUnit.SECONDS));
            worker.interrupt();
            assertTrue("Python worker did not leave after cancellation", finished.await(3, TimeUnit.SECONDS));
            assertNotNull(failure.get());
            assertTrue(messages(failure.get()).contains("cancelled"));
            assertTrue(new JSONObject(spider.action("ready")).getBoolean("ready"));
        } finally { spider.close(); spider.destroy(); }
    }

    public void testAsyncPythonMethodsAreRejectedAndBackgroundDialogsCannotClaimUi() throws Exception {
        for (String method : new String[]{"    async def action(self, action):\n        return {}\n",
                "    def action(self, action):\n        self.dialog({'message':'background'})\n        return {}\n"}) {
            String source = "from base.spider import Spider as Base\nclass Spider(Base):\n" + method;
            try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
                JSONObject payload = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
                try {
                    try { action(payload, "login"); fail("Unsupported invocation accepted"); }
                    catch (Exception error) { assertTrue(messages(error).contains(method.contains("async") ? "synchronous" : "active interaction for this provider")); }
                } finally { invoke(payload, "destroy", new JSONArray()); }
            }
        }
    }

    public void testPythonProxyUsesTheOwnedBridgeHttpRoute() throws Exception {
        String source = """
                from base.spider import Spider as Base
                class Spider(Base):
                    def playerContent(self, flag, id, vipFlags):
                        return {'parse':0, 'url':self.proxyUrl({'fixture':'python'})}
                    def proxy(self, params):
                        return [200, 'text/plain', 'owned-python', {'X-Fixture':'python'}]
                """;
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.py"), source, UUID.randomUUID().toString());
            BridgeServer.start(InstrumentationRegistry.getInstrumentation().getTargetContext());
            try {
                JSONObject result = (JSONObject) invoke(payload, "play", new JSONArray().put("line").put("episode").put(new JSONArray()));
                String url = result.getString("url");
                assertTrue(url.contains("/proxy/media/"));
                try (Response response = new OkHttpClient().newCall(new Request.Builder().url(url).build()).execute()) {
                    assertEquals(200, response.code());
                    assertEquals("owned-python", response.body().string());
                }
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    private static JSONObject descriptor(String url, String source) throws Exception {
        return new JSONObject().put("schema", 1).put("rootURL", url)
                .put("sha256", BridgeJavaScriptDescriptor.sha256(source.getBytes(StandardCharsets.UTF_8)));
    }
    private static JSONObject payload(String url, String source, String configuration) throws Exception {
        return new JSONObject().put("configurationID", configuration).put("siteKey", "same-site")
                .put("providerOwnerID", UUID.randomUUID().toString()).put("api", url).put("ext", "{}")
                .put("hosts", new JSONArray()).put("jarURL", "").put("jarMD5", "").put("python", descriptor(url, source));
    }
    private static Object invoke(JSONObject payload, String method, JSONArray arguments) throws Exception {
        return DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext())
                .invoke(new JSONObject(payload.toString()).put("method", method).put("arguments", arguments));
    }
    private static JSONObject action(JSONObject payload, String value) throws Exception {
        return (JSONObject) invoke(payload, "action", new JSONArray().put(value));
    }
    private static String messages(Throwable error) {
        StringBuilder result = new StringBuilder();
        for (int i = 0; error != null && i < 12; i++, error = error.getCause()) result.append(error.getMessage()).append('\n');
        return result.toString();
    }
}
