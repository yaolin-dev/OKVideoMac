package com.okvideomac.dexbridge;

import android.content.Context;
import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

/** Actual JNI provider -> RPC owner -> isolated WebView -> Net cookies. */
public final class FongMiWebInteractionTest extends TestCase {
    private final OkHttpClient client = new OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build();
    private Context context;
    private NetworkFixtureServer server;
    private JSONObject payload;
    private String interaction;
    private final java.util.concurrent.atomic.AtomicInteger retryRequests = new java.util.concurrent.atomic.AtomicInteger();

    @Override protected void setUp() throws Exception {
        context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        AtomicReference<String> source = new AtomicReference<>("");
        server = new NetworkFixtureServer(request -> {
            if (request.path.startsWith("/root.js")) return NetworkFixtureServer.Reply.text(source.get());
            if (request.path.startsWith("/retry") && retryRequests.incrementAndGet() == 1 || request.path.startsWith("/missing-image"))
                return new NetworkFixtureServer.Reply(503, Map.of("Content-Type", "text/html"), "Synthetic unavailable".getBytes(StandardCharsets.UTF_8), true);
            if (request.path.startsWith("/offline")) return new NetworkFixtureServer.Reply(302, Map.of("Location", "http://127.0.0.1:1/unreachable"), new byte[0], true);
            if (request.path.startsWith("/timeout")) try { Thread.sleep(65000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
            if (request.path.startsWith("/slow")) try { Thread.sleep(17000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
            String page = "<html><body>OKVideo owned web compatibility fixture" + (request.path.startsWith("/subresource") ? "<img src='/missing-image'>" : "") +
                    (request.path.startsWith("/waiting") ? "" : (request.path.startsWith("/alert") ? "<script>alert('Owned web prompt');</script>" : "") + "<script>document.cookie='session=from-web==; Path=/; SameSite=Lax';</script>") + "</body></html>";
            return new NetworkFixtureServer.Reply(request.path.startsWith("/challenge") ? 403 : 200, request.path.startsWith("/challenge") ? Map.of("Content-Type", "text/html; charset=utf-8", "Cf-Mitigated", "challenge") : Map.of("Content-Type", "text/html; charset=utf-8"), page.getBytes(StandardCharsets.UTF_8), true);
        });
        String script = "import {Spider,openWeb,net,local} from 'catvod'; const base=" + JSONObject.quote(server.url("/")) + ";" +
                "const options=(path='login')=>({url:base+path,mode:'view',cookie:[{keys:['session']}]});" +
                "export default class extends Spider {action(value){if(value==='read')return {cookie:net.getCookie(base),ua:net.getUserAgent(),calls:Number(local.get('calls')||0)};" +
                "local.set('calls',Number(local.get('calls')||0)+1);net.setCookie(base,'session=before; Path=/');" +
                "return value==='result'?{web:options()}:{opened:openWeb(options(['alert','waiting','retry','offline','subresource','slow','challenge','timeout'].includes(value)?value:'login'))}}" +
                "playerContent(flag,id){local.set('calls',Number(local.get('calls')||0)+1);" +
                "if(net.getCookie(base).includes('session=from-web=='))return {parse:0,url:'https://media.fixture.invalid/verified.mp4'};" +
                "net.setCookie(base,'session=before; Path=/');return {web:options(id==='cancel'?'waiting':'login')}}}";
        source.set(script);
        JSONObject descriptor = new JSONObject().put("schema", 1).put("rootURL", server.url("/root.js"))
                .put("modules", new JSONArray().put(new JSONObject().put("url", server.url("/root.js"))
                        .put("sha256", BridgeJavaScriptDescriptor.sha256(script.getBytes(StandardCharsets.UTF_8)))));
        interaction = UUID.randomUUID().toString();
        payload = new JSONObject().put("configurationID", UUID.randomUUID().toString()).put("siteKey", "web-fixture")
                .put("providerOwnerID", UUID.randomUUID().toString()).put("api", server.url("/root.js"))
                .put("jarURL", "").put("jarMD5", "").put("hosts", new JSONArray()).put("javaScript", descriptor);
        BridgeServer.start(context);
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (true) {
            try (Response response = client.newCall(new Request.Builder().url("http://127.0.0.1:9978/health").build()).execute()) {
                if (response.isSuccessful()) break;
            } catch (java.io.IOException error) { if (System.nanoTime() >= end) throw error; }
            Thread.sleep(20);
        }
    }

    @Override protected void tearDown() throws Exception {
        BridgeInteractionRegistry.cancel(interaction);
        BridgeServer.releaseTerminalInteraction(context, interaction);
        invoke("destroy", new JSONArray());
        server.close();
        InstrumentationRegistry.getInstrumentation().waitForIdleSync();
    }

    public void testJavaScriptOpenWebCompletesExactActionWithoutReplay() throws Exception { action("open"); }

    public void testResultWebCompletesExactActionWithoutReplay() throws Exception { action("result"); }

    private void action(String value) throws Exception {
        JSONObject response = rpc("action", new JSONArray().put(value));
        assertTrue(response.toString(), response.getBoolean("ok"));
        JSONObject state = awaitCompleted();
        assertFalse(state.getBoolean("userConfirmed"));
        assertEquals("providerWebCookies", state.getString("completionSource"));
        JSONObject read = (JSONObject) invoke("action", new JSONArray().put("read"));
        assertEquals("session=from-web==", read.getString("cookie"));
        String userAgent = read.getString("ua");
        assertTrue(userAgent, userAgent.contains("Mozilla/5.0"));
        assertEquals(userAgent, server.requests.stream().filter(request -> request.path.startsWith("/" + ((value.equals("subresource") || value.equals("challenge")) ? value : "login")))
                .findFirst().orElseThrow().headers.get("user-agent"));
        assertEquals("Mutating action must never be replayed", 1, read.getInt("calls"));
        JSONObject other = new JSONObject(payload.toString()).put("configurationID", UUID.randomUUID().toString());
        try {
            JSONObject foreign = (JSONObject) DexSpiderRegistry.get(context).invoke(other.put("method", "action").put("arguments", new JSONArray().put("read")));
            assertEquals("", foreign.getString("cookie"));
        } finally { DexSpiderRegistry.get(context).invoke(other.put("method", "destroy").put("arguments", new JSONArray())); }
    }

    public void testPlaybackWebLoginContinuesSameProviderExactlyOnce() throws Exception {
        JSONObject response = rpc("play", new JSONArray().put("line").put("episode").put(new JSONArray()));
        assertTrue(response.toString(), response.getBoolean("ok"));
        assertTrue(response.toString(), response.toString().contains("verified.mp4"));
        JSONObject read = (JSONObject) invoke("action", new JSONArray().put("read"));
        assertEquals(2, read.getInt("calls"));
        assertEquals("session=from-web==", read.getString("cookie"));
    }

    public void testCancelledWebLoginNeverRetriesPlayback() throws Exception {
        CompletableFuture<JSONObject> pending = CompletableFuture.supplyAsync(() -> {
            try { return rpc("play", new JSONArray().put("line").put("cancel").put(new JSONArray())); }
            catch (Exception error) { throw new RuntimeException(error); }
        });
        try {
            long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8);
            boolean visible = false;
            while (System.nanoTime() < end) {
                if (BridgeActivity.uiState(context, interaction).optBoolean("uiObserved", false)) { visible = true; break; }
                if (pending.isDone()) fail("Playback returned before login was shown: " + pending.get());
                Thread.sleep(30);
            }
            assertTrue("Owned web window did not appear", visible);
            BridgeInteractionRegistry.cancel(interaction);
            BridgeServer.releaseTerminalInteraction(context, interaction);
            assertFalse(pending.get(6, TimeUnit.SECONDS).getBoolean("ok"));
            assertEquals(1, ((JSONObject) invoke("action", new JSONArray().put("read"))).getInt("calls"));
        } finally { if (!pending.isDone()) pending.cancel(true); }
    }

    public void testBackgroundOpenWebCannotAcquireAnyInteraction() throws Exception {
        JSONObject response = (JSONObject) invoke("action", new JSONArray().put("open"));
        assertFalse(response.getBoolean("opened"));
        assertEquals("session=before", ((JSONObject) invoke("action", new JSONArray().put("read"))).getString("cookie"));
        assertFalse(server.requests.stream().anyMatch(request -> request.path.startsWith("/login")));
    }

    public void testClosingBrowserAlsoDismissesItsJavaScriptPrompt() throws Exception {
        JSONObject response = rpc("action", new JSONArray().put("alert"));
        assertTrue(response.toString(), response.getBoolean("ok"));
        BridgeActionActivity activity = BridgeActionActivity.currentActivity();
        assertNotNull(activity); assertEquals(interaction, activity.ownedInteractionID());
        BridgeDialogWindowTracker tracker = new BridgeDialogWindowTracker(activity, interaction);
        try {
            long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
            boolean prompt = false;
            while (System.nanoTime() < end) {
                if (tracker.snapshot().stack.size() >= 2) { prompt = true; break; }
                Thread.sleep(20);
            }
            assertTrue("The owned JS prompt must appear", prompt);
            InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> activity.attachConfigurationWebDialog(null));
            InstrumentationRegistry.getInstrumentation().waitForIdleSync();
            assertTrue("No child prompt may survive browser dismissal", tracker.snapshot().stack.isEmpty());
            assertFalse(BridgeInteractionRegistry.state(interaction).optBoolean("webLoginCompleted"));
            assertEquals("session=before", ((JSONObject) invoke("action", new JSONArray().put("read"))).getString("cookie"));
        } finally { tracker.release(); }
    }

    public void testMainHTTPFailureShowsReasonAndRetryDoesNotReplayAction() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("retry")).getBoolean("ok"));
        awaitText("HTTP 503");
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("webLoginCompleted"));
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("terminal"));
        clickRetry(); awaitCompleted();
        assertEquals(2, retryRequests.get());
        assertEquals(1, ((JSONObject) invoke("action", new JSONArray().put("read"))).getInt("calls"));
    }
    public void testInteractiveVerificationDocumentIsNotReplacedByHTTPError() throws Exception { action("challenge"); }
    public void testSubresourceHTTPFailureDoesNotFailLogin() throws Exception { action("subresource"); }
    public void testSlowPagePastFifteenSecondsCanCompleteSameAction() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("slow")).getBoolean("ok"));
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(23);
        boolean completed = false;
        while (System.nanoTime() < end) {
            if (BridgeInteractionRegistry.state(interaction).optBoolean("webLoginCompleted")) { completed = true; break; }
            Thread.sleep(50);
        }
        assertTrue("Slow page must complete without reissuing action", completed);
        assertEquals(1, ((JSONObject) invoke("action", new JSONArray().put("read"))).getInt("calls"));
    }
    public void testMainNetworkFailureHasReasonAndCanCancel() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("offline")).getBoolean("ok"));
        awaitText("网络错误");
        android.app.Dialog dialog = dialog();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(dialog::cancel);
        awaitCancelled();
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("webLoginCompleted"));
    }
    public void testRendererExitReleasesDeadWebViewAndRetryIgnoresOldCallbacks() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("waiting")).getBoolean("ok"));
        android.webkit.WebView old = awaitWeb();
        // Wait for the renderer to be created by a real document.
        Thread.sleep(1000);
        AtomicReference<android.webkit.WebViewClient> client = new AtomicReference<>();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            client.set(old.getWebViewClient());
            assertNotNull(old.getWebViewRenderProcess());
            assertTrue(old.getWebViewRenderProcess().terminate());
        });
        awaitText("渲染进程");
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("terminal"));
        clickRetry(); android.webkit.WebView fresh = awaitWeb(); assertNotSame(old, fresh);
        Thread.sleep(1000);
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> client.get().onPageFinished(old, server.url("/waiting")));
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("webLoginCompleted"));
        assertEquals(1, ((JSONObject) invoke("action", new JSONArray().put("read"))).getInt("calls"));
        assertTrue(server.requests.stream().filter(r -> r.path.startsWith("/waiting")).count() >= 2);
    }
    public void testMainDocumentTimeoutIsVisibleAndReleasesWebView() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("timeout")).getBoolean("ok"));
        awaitText("60 秒", 70);
        android.app.Dialog shown = dialog();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            assertNull(find(shown.getWindow().getDecorView(), android.webkit.WebView.class));
            assertTrue(find(shown.getWindow().getDecorView(), "configurationWebRetry").isShown());
            shown.cancel();
        });
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("webLoginCompleted"));
        awaitCancelled();
    }
    public void testRapidPageReloadsKeepOneBrowserAndDoNotReplayAction() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("waiting")).getBoolean("ok"));
        android.webkit.WebView first = awaitWeb();
        android.app.Dialog shown = dialog();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            android.view.ViewGroup toolbar = (android.view.ViewGroup) ((android.view.ViewGroup) first.getParent()).getChildAt(1);
            android.view.View reload = toolbar.getChildAt(1);
            assertEquals("Reload", reload.getContentDescription());
            reload.performClick(); reload.performClick();
        });
        android.webkit.WebView last = awaitWeb(); assertNotSame(first, last);
        Thread.sleep(1200);
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> last.evaluateJavascript("document.cookie='session=from-web==; Path=/; SameSite=Lax'", null));
        awaitCompleted();
        assertEquals(1, ((JSONObject) invoke("action", new JSONArray().put("read"))).getInt("calls"));
    }

    public void testClosingDuringLoadRejectsLateCompletion() throws Exception {
        assertTrue(rpc("action", new JSONArray().put("waiting")).getBoolean("ok"));
        android.webkit.WebView old = awaitWeb();
        AtomicReference<android.webkit.WebViewClient> client = new AtomicReference<>();
        android.app.Dialog dialog = dialog();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { client.set(old.getWebViewClient()); dialog.cancel(); });
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> client.get().onPageFinished(old, server.url("/login")));
        awaitCancelled();
        assertFalse(BridgeInteractionRegistry.state(interaction).getBoolean("webLoginCompleted"));
    }
    private void awaitCancelled() throws Exception {
        // Dialog.cancel() posts OnCancelListener to the main Handler; observing
        // immediately after runOnMainSync races that queued lifecycle event.
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (System.nanoTime() < end) {
            if ("cancelled".equals(BridgeInteractionRegistry.state(interaction).optString("outcome"))) return;
            Thread.sleep(10);
        }
        assertEquals("cancelled", BridgeInteractionRegistry.state(interaction).getString("outcome"));
    }

    private android.app.Dialog dialog() throws Exception {
        java.lang.reflect.Field f = BridgeActionActivity.class.getDeclaredField("configurationWebDialog"); f.setAccessible(true);
        return (android.app.Dialog) f.get(BridgeActionActivity.currentActivity());
    }
    private android.view.View find(android.view.View view, Object tag) {
        if (tag instanceof Class && ((Class<?>) tag).isInstance(view) || tag.equals(view.getTag())) return view;
        if (view instanceof android.view.ViewGroup) {
            android.view.ViewGroup group = (android.view.ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) { android.view.View result = find(group.getChildAt(i), tag); if (result != null) return result; }
        }
        return null;
    }
    private void awaitText(String fragment) throws Exception { awaitText(fragment, 8); }
    private void awaitText(String fragment, int seconds) throws Exception {
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(seconds);
        while (System.nanoTime() < end) {
            AtomicReference<String> text = new AtomicReference<>("");
            android.app.Dialog dialog = dialog();
            if (dialog != null) InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
                android.widget.TextView label = (android.widget.TextView) find(dialog.getWindow().getDecorView(), "configurationWebStatus");
                if (label != null && label.isShown()) text.set(label.getText().toString());
            });
            if (text.get().contains(fragment)) return;
            Thread.sleep(50);
        }
        AtomicReference<String> observed = new AtomicReference<>("");
        android.app.Dialog last = dialog();
        if (last != null) InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            android.widget.TextView label = (android.widget.TextView) find(last.getWindow().getDecorView(), "configurationWebStatus");
            observed.set(label == null ? "missing status" : label.getText().toString() + " shown=" + label.isShown());
        });
        fail("Expected visible page failure: " + fragment + "; observed=" + observed.get());
    }
    private android.webkit.WebView awaitWeb() throws Exception {
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8);
        while (System.nanoTime() < end) {
            AtomicReference<android.webkit.WebView> value = new AtomicReference<>();
            android.app.Dialog dialog = dialog();
            if (dialog != null) InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> value.set((android.webkit.WebView) find(dialog.getWindow().getDecorView(), android.webkit.WebView.class)));
            if (value.get() != null) return value.get();
            Thread.sleep(50);
        }
        throw new AssertionError("Expected a live owned WebView");
    }
    private void clickRetry() throws Exception {
        android.app.Dialog dialog = dialog();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            android.view.View button = find(dialog.getWindow().getDecorView(), "configurationWebRetry");
            assertNotNull(button); assertTrue(button.isShown()); assertTrue(button.performClick());
        });
    }

    private JSONObject awaitCompleted() throws Exception {
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8);
        while (System.nanoTime() < end) {
            JSONObject state = BridgeInteractionRegistry.state(interaction);
            if (state.optBoolean("webLoginCompleted") && state.optBoolean("terminal")) return state;
            Thread.sleep(30);
        }
        throw new AssertionError("Web login did not complete: " + BridgeInteractionRegistry.state(interaction));
    }

    private Object invoke(String method, JSONArray args) throws Exception {
        return DexSpiderRegistry.get(context).invoke(new JSONObject(payload.toString()).put("method", method).put("arguments", args));
    }

    private JSONObject rpc(String method, JSONArray args) throws Exception {
        JSONObject request = new JSONObject(payload.toString()).put("method", method).put("arguments", args)
                .put("interactionID", interaction).put("interactionKind", method.equals("play") ? "playback" : "configuration")
                .put("monitorsAuthorization", true).put("observesOptionalUI", !method.equals("play"));
        try (Response response = client.newCall(new Request.Builder().url("http://127.0.0.1:9978/v1/invoke")
                .post(RequestBody.create(request.toString(), MediaType.get("application/json"))).build()).execute()) {
            return new JSONObject(response.body().string());
        }
    }
}
