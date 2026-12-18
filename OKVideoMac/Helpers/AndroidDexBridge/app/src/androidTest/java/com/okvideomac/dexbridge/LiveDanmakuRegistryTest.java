package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.crawler.Spider;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.lang.reflect.Field;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;

public final class LiveDanmakuRegistryTest extends TestCase {
    public void testUriContractPreservesEncodedSlashAndCase() throws Exception {
        assertEquals("a/b?中", LiveDanmakuRegistry.sourceID("SPIDER://Case_Key//a%2Fb%3F中//", "Case_Key"));
        for (String value : new String[]{"https://Case_Key/a", "spider://other/a", "spider://Case_Key/", "spider://Case_Key/a/b", "spider://Case_Key/a?", "spider://Case_Key/a#"}) {
            try { LiveDanmakuRegistry.sourceID(value, "Case_Key"); fail(value); }
            catch (IllegalArgumentException expected) { }
        }
    }

    public void testJavaSubscriptionOwnershipCloseAndLateMessages() throws Exception {
        AtomicReference<Consumer<JSONObject>> emitter = new AtomicReference<>();
        AtomicInteger closed = new AtomicInteger();
        CountDownLatch opened = new CountDownLatch(1);
        try (Fixture fixture = new Fixture(new Spider() {
            @Override public AutoCloseable danmaku(String id, Consumer<JSONObject> emit) throws Exception {
                assertEquals("a/b?中", id); emitter.set(emit);
                emit.accept(new JSONObject().put("state", "ready"));
                emit.accept(new JSONObject().put("text", "hello")); opened.countDown();
                return closed::incrementAndGet;
            }
        })) {
            String token = UUID.randomUUID().toString();
            fixture.open(token, "a%2Fb%3F中"); assertTrue(opened.await(3, TimeUnit.SECONDS));
            JSONObject polled = fixture.poll(token);
            assertEquals(2, polled.getJSONArray("events").length()); assertFalse(polled.getBoolean("closed"));
            JSONObject other = new JSONObject(fixture.request.toString()).put("providerOwnerID", "wrong");
            try { fixture.invoke(other, "danmakuPoll", new JSONArray().put(token)); fail("owner mismatch"); }
            catch (IllegalStateException expected) { }
            JSONObject changedInstance = new JSONObject(fixture.request.toString()).put("ext", "changed-init");
            try { fixture.invoke(changedInstance, "danmakuPoll", new JSONArray().put(token)); fail("instance mismatch"); }
            catch (IllegalStateException expected) { }
            emitter.get().accept(new JSONObject().put("text", "pending before cancellation"));
            fixture.close(token); fixture.close(token); assertEquals(1, closed.get());
            emitter.get().accept(new JSONObject().put("text", "late"));
            assertEquals(0, fixture.poll(token).getJSONArray("events").length());
            assertTrue(fixture.poll(token).getBoolean("closed"));
        }
    }

    public void testConfigurationSwitchAndDestroyCloseBeforeReplacingDns() throws Exception {
        AtomicInteger closed = new AtomicInteger(); CountDownLatch opened = new CountDownLatch(1);
        try (Fixture first = new Fixture(new Spider() {
            @Override public AutoCloseable danmaku(String id, Consumer<JSONObject> emit) {
                opened.countDown(); return closed::incrementAndGet;
            }
        }); Fixture second = new Fixture(new Spider() {})) {
            String token = UUID.randomUUID().toString(); first.open(token, "id"); assertTrue(opened.await(3, TimeUnit.SECONDS));
            second.invoke(second.request, "init", new JSONArray()); assertEquals(1, closed.get());
            first.open(UUID.randomUUID().toString(), "id");
            first.invoke(first.request, "destroy", new JSONArray());
            // The second open may be cancelled before entering the provider;
            // it must still finish without acquiring a stale DNS lease.
            assertTrue(closed.get() >= 1 && closed.get() <= 2);
        }
    }

    public void testQueueIsBoundedAndInvalidEventClosesSubscription() throws Exception {
        AtomicReference<Consumer<JSONObject>> emitter = new AtomicReference<>();
        CountDownLatch opened = new CountDownLatch(1), closed = new CountDownLatch(1);
        try (Fixture fixture = new Fixture(new Spider() {
            @Override public AutoCloseable danmaku(String id, Consumer<JSONObject> emit) {
                emitter.set(emit); opened.countDown(); return closed::countDown;
            }
        })) {
            String token = UUID.randomUUID().toString(); fixture.open(token, "id"); assertTrue(opened.await(3, TimeUnit.SECONDS));
            for (int i = 0; i < 300; i++) emitter.get().accept(new JSONObject().put("text", "item" + i).put("type", 6).put("colors", new JSONArray().put(0).put(0xffffff)));
            JSONArray a = fixture.poll(token).getJSONArray("events"), b = fixture.poll(token).getJSONArray("events");
            assertEquals(128, a.length()); assertEquals(128, b.length()); assertEquals("item44", a.getJSONObject(0).getString("text"));
            emitter.get().accept(new JSONObject().put("text", "bad").put("size", true));
            assertTrue(closed.await(3, TimeUnit.SECONDS));
            JSONObject error = fixture.poll(token); assertTrue(error.getBoolean("closed"));
            assertEquals("error", error.getJSONArray("events").getJSONObject(0).getString("state"));
        }
    }

    public void testMissingSubscriptionAndInvalidEventTypesAreErrors() throws Exception {
        try (Fixture fixture = new Fixture(new Spider() {
            @Override public AutoCloseable danmaku(String id, Consumer<JSONObject> emit) { return null; }
        })) {
            String token = UUID.randomUUID().toString(); fixture.open(token, "id");
            JSONObject value = awaitEvents(() -> fixture.poll(token));
            assertTrue(value.getBoolean("closed")); assertEquals("error", value.getJSONArray("events").getJSONObject(0).getString("state"));
        }
        for (String value : new String[]{"{\"text\":\"a\",\"color\":true}", "{\"text\":\"a\",\"type\":1.5}",
                "{\"text\":\"a\",\"colors\":[1]}", "{\"state\":\"ready\",\"text\":\"a\"}", "{\"state\":\"ready\",\"msg\":1}"}) {
            try { LiveDanmakuRegistry.Entry.validate(new JSONObject(value)); fail(value); } catch (IllegalArgumentException expected) { }
        }
    }

    public void testIdleHostAndCancelledOpenReleaseExactlyOnce() throws Exception {
        LiveDanmakuRegistry registry = new LiveDanmakuRegistry(100);
        BridgeProviderOwnerRegistry.Binding owner = new BridgeProviderOwnerRegistry.Binding("owner", "config", "site", "", "jar");
        CountDownLatch closed = new CountDownLatch(1);
        String token = UUID.randomUUID().toString();
        registry.open(token, owner, entry -> entry.subscribe(emit -> closed::countDown));
        assertTrue(closed.await(3, TimeUnit.SECONDS));
        assertTrue(registry.poll(token, owner).getBoolean("closed"));
        String cancelled = UUID.randomUUID().toString(); registry.close(cancelled, owner);
        try { registry.open(cancelled, owner, entry -> fail("cancelled start")); fail("cancelled token reused"); }
        catch (IllegalStateException expected) { }
    }

    interface Poll { JSONObject run() throws Exception; }
    static JSONObject awaitEvents(Poll poll) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(8);
        do {
            JSONObject result = poll.run();
            if (result.getJSONArray("events").length() > 0) return result;
            Thread.sleep(20);
        } while (System.nanoTime() < deadline);
        throw new AssertionError("No live danmaku events");
    }

    static final class Fixture implements AutoCloseable {
        final DexSpiderRegistry registry = DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext());
        final JSONObject request; final Map<String, Spider> spiders; final String key;
        @SuppressWarnings("unchecked") Fixture(Spider spider) throws Exception {
            String id = UUID.randomUUID().toString(), jar = "https://fixture.invalid/" + id + ".jar";
            Field field = DexSpiderRegistry.class.getDeclaredField("spiders"); field.setAccessible(true);
            spiders = (Map<String, Spider>) field.get(registry);
            request = new JSONObject().put("configurationID", id).put("providerOwnerID", id).put("jarURL", jar)
                    .put("siteKey", "fixture").put("api", "csp_Fixture");
            key = DexSpiderRegistry.spiderKey(request, "fixture"); spiders.put(key, spider);
        }
        Object invoke(JSONObject payload, String method, JSONArray arguments) throws Exception {
            return registry.invoke(new JSONObject(payload.toString()).put("method", method).put("arguments", arguments));
        }
        void open(String token, String id) throws Exception { invoke(request, "danmakuOpen", new JSONArray().put(token).put("spider://fixture/" + id)); }
        JSONObject poll(String token) throws Exception { return (JSONObject) invoke(request, "danmakuPoll", new JSONArray().put(token)); }
        void close(String token) throws Exception { invoke(request, "danmakuClose", new JSONArray().put(token)); }
        @Override public void close() throws Exception { invoke(request, "destroy", new JSONArray()); spiders.remove(key); }
    }
}
