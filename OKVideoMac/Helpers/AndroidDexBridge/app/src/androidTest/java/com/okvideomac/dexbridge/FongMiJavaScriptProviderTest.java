package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

/** Real HTTP -> descriptor -> registry -> upstream JNI Spider -> media route. */
public final class FongMiJavaScriptProviderTest extends TestCase {
    private final OkHttpClient client = new OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build();

    public void testRealtimeSubscriptionUsesRealRuntimeAndStopsExactlyOnce() throws Exception {
        String source = "import {Spider} from 'catvod'; export default class extends Spider {danmaku(id,emit){emit({text:id});return ()=>{this.closed=(this.closed||0)+1;emit({text:'late'})}}action(){return {closed:this.closed||0}}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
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

    public void testLiveProxyCapabilitiesRetainExactProviderAndChannelHeaders() throws Exception {
        String source = "import {Spider,proxyUrl} from 'catvod'; export default class extends Spider {"
                + "init(ext){this.identity=ext}liveContent(){return '#EXTM3U\\n#EXTINF:-1,Live\\n'+proxyUrl({fixture:'live'})}"
                + "proxy(p){return [200,'text/plain',this.identity+':'+p['x-channel']]}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject first = payload(server.url("/root.js"), source, UUID.randomUUID().toString()).put("ext", "alpha");
            JSONObject second = payload(server.url("/root.js"), source, UUID.randomUUID().toString()).put("ext", "beta");
            BridgeServer.start(InstrumentationRegistry.getInstrumentation().getTargetContext()); awaitBridge();
            try {
                String one = (String) invoke(first, "live", new JSONArray().put("opaque"));
                String two = (String) invoke(second, "live", new JSONArray().put("opaque"));
                String a = one.substring(one.lastIndexOf('\n') + 1), b = two.substring(two.lastIndexOf('\n') + 1);
                JSONArray routes = new JSONArray().put(new JSONObject().put("url", a).put("header", new JSONObject().put("X-Channel", "one")))
                        .put(new JSONObject().put("url", a).put("header", new JSONObject().put("X-Channel", "two")));
                JSONArray caps = (JSONArray) invoke(first, "liveMedia", new JSONArray().put(routes));
                String other = ((JSONArray) invoke(second, "liveMedia", new JSONArray().put(new JSONArray().put(
                        new JSONObject().put("url", b).put("header", new JSONObject().put("X-Channel", "other")))))).getString(0);
                assertTrue(caps.getString(0).contains("/proxy/media/"));
                assertFalse(caps.getString(0).equals(caps.getString(1)));
                for (int index = 0; index < 3; index++) {
                    String cap = index == 2 ? other : caps.getString(index);
                    try (Response response = client.newCall(new Request.Builder().url(cap).build()).execute()) {
                        assertEquals(200, response.code());
                        assertEquals(index == 2 ? "beta:other" : index == 0 ? "alpha:one" : "alpha:two", response.body().string());
                    }
                }
                try (Response response = client.newCall(new Request.Builder().url(a).build()).execute()) { assertEquals(410, response.code()); }
                try {
                    invoke(second, "liveMedia", new JSONArray().put(new JSONArray().put(new JSONObject().put("url", caps.getString(0)))));
                    fail("Another provider reused a live media capability");
                } catch (Exception expected) { assertTrue(messages(expected).contains("different provider")); }
                invoke(first, "destroy", new JSONArray());
                try (Response response = client.newCall(new Request.Builder().url(caps.getString(0)).build()).execute()) { assertEquals(410, response.code()); }
            } finally { invoke(first, "destroy", new JSONArray()); invoke(second, "destroy", new JSONArray()); }
        }
    }

    public void testLiveDocumentsRemainCompleteThroughRealRuntime() throws Exception {
        String source = "import {Spider} from 'catvod'; export default class extends Spider {liveContent(url){return url}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
            try {
                for (String document : new String[]{"国内,#genre#\n一,https://media.invalid/one\n二,https://media.invalid/two",
                        "#EXTM3U\n#EXTINF:-1,频道\nhttps://media.invalid/live\n",
                        "[{\"name\":\"Live\",\"channel\":[]}]"}) {
                    assertEquals(document, invoke(payload, "live", new JSONArray().put(document)));
                }
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testDescriptorRejectsMissingDuplicateAndNonHttpIdentities() throws Exception {
        String url = "https://fixture.invalid/root.js";
        JSONObject valid = descriptor(url, "export default {};");
        assertEquals(64, new BridgeJavaScriptDescriptor(valid).identity.length());
        for (JSONObject invalid : new JSONObject[]{
                new JSONObject(valid.toString()).put("rootURL", "file:///tmp/provider.js"),
                new JSONObject(valid.toString()).put("rootURL", "https://fixture.invalid/other.js"),
                new JSONObject(valid.toString()).put("modules", new JSONArray()),
                new JSONObject(valid.toString()).put("schema", 2),
                new JSONObject(valid.toString()).put("modules", new JSONArray().put(valid.getJSONArray("modules").get(0)).put(valid.getJSONArray("modules").get(0)))}) {
            try { new BridgeJavaScriptDescriptor(invalid); fail("Invalid descriptor accepted"); }
            catch (IllegalArgumentException expected) { }
        }
    }

    public void testChangedSourceFailsBeforeAnyProviderSideEffect() throws Exception {
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(
                "import {Spider,net} from 'catvod'; await net.req('http://127.0.0.1/side-effect'); export default class extends Spider {}"))) {
            JSONObject payload = payload(server.url("/root.js"), "import {Spider} from 'catvod'; export default class extends Spider {}", UUID.randomUUID().toString());
            try { invoke(payload, "home", new JSONArray().put(true)); fail("Changed script must be rejected"); }
            catch (Exception expected) { assertTrue(expected.getMessage().contains("changed after inspection")); }
            assertEquals("/root.js", server.take().path);
            assertTrue(server.requests.isEmpty());
        }
    }

    public void testConcurrentInitializationAndStorageAreScopedByConfiguration() throws Exception {
        String source = "import {Spider,local,net} from 'catvod'; export default class extends Spider {" +
                "init(){local.set('init',Number(local.get('init')||0)+1)}" +
                "action(value){if(value) {local.set('value',value);net.setCookie('https://cookie.invalid/','session='+value+'; Max-Age=3600; Secure')};" +
                "return {site:this.siteKey,init:local.get('init'),value:local.get('value'),cookie:net.getCookie('https://cookie.invalid/')}}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject first = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
            JSONObject second = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
            try {
                CompletableFuture<JSONObject> a = CompletableFuture.supplyAsync(() -> action(first, "alpha"));
                CompletableFuture<JSONObject> b = CompletableFuture.supplyAsync(() -> action(first, "alpha"));
                assertEquals(1, a.get(15, TimeUnit.SECONDS).getInt("init"));
                assertEquals(1, b.get(15, TimeUnit.SECONDS).getInt("init"));
                JSONObject other = action(second, "");
                assertTrue(other.isNull("value")); assertEquals("", other.getString("cookie"));
                assertEquals("same-site", other.getString("site"));
                invoke(first, "destroy", new JSONArray());
                JSONObject reopened = action(first, "");
                assertEquals("alpha", reopened.getString("value"));
                assertEquals("session=alpha", reopened.getString("cookie"));
                assertEquals(2, reopened.getInt("init"));
                assertEquals(3, server.requests.size()); // first, other config, explicit reopen
            } finally { invoke(first, "destroy", new JSONArray()); invoke(second, "destroy", new JSONArray()); }
        }
    }

    public void testStaticDependencyDigestAndDynamicImportUseBoundedOwnedLoader() throws Exception {
        String root = "import {Spider} from 'catvod'; import {value} from './helper.js'; export default class extends Spider {async action(){return {value,late:(await import('./late.js')).value}}}";
        String helper = "export const value='static';", late = "export const value='dynamic';";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(
                request.path.equals("/root.js") ? root : request.path.equals("/helper.js") ? helper : late))) {
            JSONObject payload = payload(server.url("/root.js"), root, UUID.randomUUID().toString());
            payload.getJSONObject("javaScript").getJSONArray("modules").put(pin(server.url("/helper.js"), helper));
            try {
                JSONObject result = action(payload, "");
                assertEquals("static", result.getString("value")); assertEquals("dynamic", result.getString("late"));
                assertEquals(3, server.requests.size());
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testModuleCloseRejectsFutureLoadsAndSizeLimitIsEnforced() throws Exception {
        byte[] oversized = new byte[5 * 1024 * 1024 + 1];
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> new NetworkFixtureServer.Reply(200, Map.of(), oversized, true))) {
            BridgeJavaScriptModule modules = new BridgeJavaScriptModule(new BridgeJavaScriptDescriptor(descriptor(server.url("/root.js"), "")), client);
            try { modules.load(server.url("/root.js")); fail("Oversized source accepted"); }
            catch (IllegalStateException expected) { assertTrue(messages(expected).contains("5 MiB")); }
            modules.close();
            try { modules.load(server.url("/next.js")); fail("Closed source owner accepted work"); }
            catch (IllegalStateException expected) { assertTrue(expected.getMessage().contains("closed")); }
        }
    }

    public void testProxyStreamCrossesRealBridgeHttpRouteWithoutTruncation() throws Exception {
        String source = "import {Spider,net,proxyUrl} from 'catvod'; export default class extends Spider {" +
                "playerContent(){return {parse:0,url:proxyUrl({fixture:'stream'})}}" +
                "async proxy(){async function* body(){for(let i=0;i<145;i++)yield new Uint8Array(65536).fill(i%251)}" +
                "const reply=await net.stream(body());return [200,'application/octet-stream',reply.stream,{'X-Fixture':'owned-js'}]}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
            BridgeServer.start(InstrumentationRegistry.getInstrumentation().getTargetContext());
            awaitBridge();
            try {
                JSONObject result = (JSONObject) invoke(payload, "play", new JSONArray().put("line").put("episode").put(new JSONArray()));
                String url = result.getString("url");
                assertTrue("The player must receive an owned media capability", url.contains("/proxy/media/"));
                try (Response response = client.newCall(new Request.Builder().url(url).build()).execute()) {
                    assertEquals(200, response.code());
                    long total = 0;
                    try (InputStream body = response.body().byteStream()) {
                        byte[] bytes = new byte[32768]; int count;
                        while ((count = body.read(bytes)) != -1) {
                            for (int i = 0; i < count; i++) assertEquals((int) (((total + i) / 65536) % 251), bytes[i] & 255);
                            total += count;
                        }
                    }
                    assertEquals(145L * 65536, total);
                }
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testBackgroundJavaScriptCannotClaimAnotherInteractionDialog() throws Exception {
        String source = "import {Spider,dialog} from 'catvod'; export default class extends Spider {async action(){await dialog({message:'background'});return {done:true}}}";
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.js"), source, UUID.randomUUID().toString());
            try {
                try { action(payload, "login"); fail("Background provider claimed a UI owner"); }
                catch (Exception expected) { assertTrue(messages(expected).contains("active interaction for this provider")); }
            } finally { invoke(payload, "destroy", new JSONArray()); }
        }
    }

    public void testJavaScriptDialogReturnsThroughItsExactInteraction() throws Exception {
        String source = "import {Spider,dialog} from 'catvod'; export default class extends Spider {async action(){" +
                "const result=await dialog({title:'Owned JS fixture',inputs:[{name:'code',value:'accepted'}]});" +
                "return {value:result?.values?.code??'cancelled',site:this.siteKey}}}";
        android.app.Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation();
        android.app.Activity host = instrumentation.startActivitySync(new android.content.Intent(
                instrumentation.getTargetContext(), BridgeActivity.class).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
        String interaction = UUID.randomUUID().toString();
        BridgeInteractionRegistry.begin(interaction, "configuration", "action");
        BridgeActivity.beginInteraction(interaction);
        BridgeDialogWindowTracker tracker = null;
        CompletableFuture<JSONObject> pending = null;
        try (NetworkFixtureServer server = new NetworkFixtureServer(request -> NetworkFixtureServer.Reply.text(source))) {
            JSONObject payload = payload(server.url("/root.js"), source, UUID.randomUUID().toString())
                    .put("interactionID", interaction).put("monitorsAuthorization", true).put("observesOptionalUI", true);
            try {
                pending = CompletableFuture.supplyAsync(() -> action(payload, "login"));
                BridgeActionActivity activity = null;
                long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(8);
                while (System.nanoTime() < deadline) {
                    activity = BridgeActionActivity.currentActivity();
                    if (activity != null && interaction.equals(activity.ownedInteractionID())) break;
                    if (pending.isDone()) pending.get();
                    Thread.sleep(20);
                }
                assertNotNull(activity);
                assertEquals(interaction, activity.ownedInteractionID());
                tracker = new BridgeDialogWindowTracker(activity, interaction);
                android.view.View root = null;
                while (System.nanoTime() < deadline) {
                    BridgeDialogWindowTracker.WindowEntry window = tracker.snapshot().topWindow();
                    if (window != null) { root = window.memberRoots.get(0); break; }
                    if (pending.isDone()) pending.get();
                    Thread.sleep(20);
                }
                assertNotNull("The JS-owned dialog must appear", root);
                android.view.View dialogRoot = root;
                instrumentation.runOnMainSync(() -> {
                    android.view.View button = dialogRoot.findViewById(android.R.id.button1);
                    assertNotNull(button); assertTrue(button.performClick());
                });
                JSONObject result = pending.get(5, TimeUnit.SECONDS);
                assertEquals("accepted", result.getString("value"));
                assertEquals("same-site", result.getString("site"));
            } finally {
                BridgeInteractionRegistry.cancel(interaction);
                BridgeActionActivity.finishIfOwnedBy(interaction);
                if (pending != null && !pending.isDone()) pending.cancel(true);
                invoke(payload, "destroy", new JSONArray());
            }
        } finally {
            if (tracker != null) tracker.release();
            BridgeProviderOwnerRegistry.releaseInteraction(interaction);
            instrumentation.runOnMainSync(host::finish);
            instrumentation.waitForIdleSync();
        }
    }

    private static JSONObject pin(String url, String source) throws Exception {
        return new JSONObject().put("url", url).put("sha256", BridgeJavaScriptDescriptor.sha256(source.getBytes(StandardCharsets.UTF_8)));
    }
    private void awaitBridge() throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (System.nanoTime() < deadline) {
            try (Response reply = client.newCall(new Request.Builder().url("http://127.0.0.1:9978/health").build()).execute()) {
                if (reply.isSuccessful()) return;
            } catch (java.io.IOException notReady) { }
            Thread.sleep(20);
        }
        fail("Dedicated fixture Bridge did not start");
    }
    private static JSONObject descriptor(String url, String source) throws Exception {
        return new JSONObject().put("schema", 1).put("rootURL", url).put("modules", new JSONArray().put(pin(url, source)));
    }
    private static JSONObject payload(String url, String source, String configuration) throws Exception {
        return new JSONObject().put("configurationID", configuration).put("siteKey", "same-site")
                .put("providerOwnerID", UUID.randomUUID().toString()).put("api", url).put("ext", "{}")
                .put("hosts", new JSONArray()).put("jarURL", "").put("jarMD5", "").put("javaScript", descriptor(url, source));
    }
    private static Object invoke(JSONObject payload, String method, JSONArray arguments) throws Exception {
        return DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext())
                .invoke(new JSONObject(payload.toString()).put("method", method).put("arguments", arguments));
    }
    private static JSONObject action(JSONObject payload, String value) {
        try { return (JSONObject) invoke(payload, "action", new JSONArray().put(value)); }
        catch (Exception error) { throw new IllegalStateException(error); }
    }
    private static String messages(Throwable error) {
        StringBuilder result = new StringBuilder();
        for (int i = 0; error != null && i < 12; i++, error = error.getCause()) result.append(error.getMessage()).append('\n');
        return result.toString();
    }
}
