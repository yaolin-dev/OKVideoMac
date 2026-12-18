package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.net.OkHttp;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import static org.junit.Assert.*;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

public final class ConfigurationNetworkPolicyTest {
    private ConfigurationHostPolicy runtimePolicy;
    private final String configuration = "network-test-" + UUID.randomUUID();

    @Before public void setup() throws Exception {
        DexSpiderRegistry registry = DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext());
        java.lang.reflect.Field field = DexSpiderRegistry.class.getDeclaredField("hostPolicy");
        field.setAccessible(true); runtimePolicy = (ConfigurationHostPolicy) field.get(registry);
        reset();
    }
    @After public void reset() throws Exception {
        if (runtimePolicy != null) try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(
                configuration + "-reset", Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM)) { }
    }
    private static JSONObject headers(String value) throws Exception {
        return new JSONObject().put("headers", new JSONArray().put(new JSONObject().put("host", "target.invalid")
                .put("header", new JSONObject().put("X-Policy", value))));
    }
    private JSONObject request(ConfigurationNetworkPolicy policy) throws Exception {
        return new JSONObject().put("configurationID", configuration).put("providerOwnerID", "fixture")
                .put("siteKey", "fixture").put("api", "csp_Fixture").put("ext", "")
                .put("jarURL", "https://fixture.invalid/fixture.jar").put("networkPolicy", policy.json());
    }
    @Test public void canonicalSnapshotIsImmutableAndChangesProviderOwnership() throws Exception {
        JSONObject input = headers("first");
        input.getJSONArray("headers").getJSONObject(0).getJSONObject("header").put("X-Second", "value");
        ConfigurationNetworkPolicy first = ConfigurationNetworkPolicy.parse(input);
        JSONObject reordered = headers("first");
        reordered.getJSONArray("headers").getJSONObject(0).put("header", new JSONObject().put("X-Second", "value").put("X-Policy", "first"));
        assertEquals(first, ConfigurationNetworkPolicy.parse(reordered));
        input.getJSONArray("headers").getJSONObject(0).getJSONObject("header").put("X-Policy", "mutated");
        assertEquals("first", first.json().getJSONArray("headers").getJSONObject(0).getJSONObject("header").getString("X-Policy"));
        ConfigurationNetworkPolicy second = ConfigurationNetworkPolicy.parse(headers("second"));
        BridgeProviderOwnerRegistry.Binding a = BridgeProviderOwnerRegistry.bind(request(first), "fixture");
        BridgeProviderOwnerRegistry.Binding b = BridgeProviderOwnerRegistry.bind(request(second), "fixture");
        assertFalse(a.sameOwner(b)); assertNotEquals(a.instanceKey, b.instanceKey);
        assertEquals(ConfigurationNetworkPolicy.SYSTEM, ConfigurationNetworkPolicy.parse(new JSONObject()));
        JSONObject dns = new JSONObject().put("doh", new JSONObject().put("name", "first").put("url", "https://dns.invalid/query"));
        ConfigurationNetworkPolicy beforeRename = ConfigurationNetworkPolicy.parse(dns);
        dns.getJSONObject("doh").put("name", "renamed");
        assertEquals(beforeRename, ConfigurationNetworkPolicy.parse(dns));
    }
    @Test public void invalidSelectedValuesFailWithoutLeakingSecrets() throws Exception {
        JSONObject dns = new JSONObject().put("doh", new JSONObject().put("url", "https://secret-user:secret-password@dns.invalid/query"));
        JSONObject ip = new JSONObject().put("doh", new JSONObject().put("url", "https://dns.invalid/query").put("ips", new JSONArray().put("not-an-IP.invalid")));
        JSONObject proxy = new JSONObject().put("proxy", new JSONArray().put(new JSONObject().put("hosts", new JSONArray().put("target.invalid"))
                .put("urls", new JSONArray().put("ftp://secret-user:secret-password@proxy.invalid:21"))));
        for (JSONObject input : Arrays.asList(dns, ip, proxy)) {
            try { ConfigurationNetworkPolicy.parse(input); fail("Invalid policy accepted"); }
            catch (IllegalArgumentException error) { assertFalse(error.getMessage().contains("secret")); }
        }
    }
    @Test public void policyChangeWaitsForLeaseAndSamePolicyCanReenter() throws Exception {
        ConfigurationNetworkPolicy a = ConfigurationNetworkPolicy.parse(headers("a")), b = ConfigurationNetworkPolicy.parse(headers("b"));
        List<ConfigurationNetworkPolicy> applied = Collections.synchronizedList(new java.util.ArrayList<>());
        ConfigurationHostPolicy policy = new ConfigurationHostPolicy(hosts -> { }, applied::add);
        ExecutorService worker = Executors.newSingleThreadExecutor();
        try {
            Future<?> replacement;
            try (ConfigurationHostPolicy.Lease outer = policy.acquire(configuration, Collections.emptyList(), a)) {
                CountDownLatch entering = new CountDownLatch(1);
                replacement = worker.submit(() -> {
                    entering.countDown();
                    try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, Collections.emptyList(), b)) { }
                    catch (Exception error) { throw new RuntimeException(error); }
                });
                assertTrue(entering.await(2, TimeUnit.SECONDS));
                assertFalse(replacement.isDone());
                try (ConfigurationHostPolicy.Lease nested = policy.acquire(configuration, Collections.emptyList(), a)) { }
                try { policy.acquire(configuration, Collections.emptyList(), b); fail("Nested policy change accepted"); }
                catch (IllegalStateException expected) { }
            }
            replacement.get(3, TimeUnit.SECONDS);
            assertEquals(Arrays.asList(a, b), applied);
        } finally { worker.shutdownNow(); }
    }
    @Test public void failedApplyRestoresPreviousPolicyAndCanBeRetried() throws Exception {
        ConfigurationNetworkPolicy a = ConfigurationNetworkPolicy.parse(headers("a")), b = ConfigurationNetworkPolicy.parse(headers("b"));
        AtomicReference<List<String>> hosts = new AtomicReference<>();
        AtomicReference<ConfigurationNetworkPolicy> active = new AtomicReference<>();
        AtomicBoolean reject = new AtomicBoolean(true);
        ConfigurationHostPolicy policy = new ConfigurationHostPolicy(hosts::set, value -> {
            if (value.equals(b) && reject.get()) throw new IllegalStateException("fixture apply failure");
            active.set(value);
        });
        List<String> oldHosts = Collections.singletonList("old.invalid=127.0.0.1"), newHosts = Collections.singletonList("new.invalid=127.0.0.1");
        try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, oldHosts, a)) { }
        try { policy.acquire(configuration, newHosts, b); fail("Missing apply failure"); }
        catch (IllegalStateException expected) { }
        assertEquals(a, active.get()); assertEquals(oldHosts, hosts.get());
        try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, oldHosts, a)) { }
        reject.set(false);
        try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, newHosts, b)) { }
        assertEquals(b, active.get()); assertEquals(newHosts, hosts.get());
    }
    @Test public void actualProxyAuthenticationAndHeadersAreRemovedOnSystemSelection() throws Exception {
        for (okhttp3.OkHttpClient client : Arrays.asList(OkHttp.client(), OkHttp.hostBuilder().build())) {
        try (HTTPFixture server = new HTTPFixture()) {
            JSONObject input = headers("selected").put("proxy", new JSONArray().put(new JSONObject()
                    .put("hosts", new JSONArray().put("target.invalid"))
                    .put("urls", new JSONArray().put("http://proxy-user:proxy-pass@127.0.0.1:" + server.port()))));
            ConfigurationNetworkPolicy selected = ConfigurationNetworkPolicy.parse(input);
            try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, Collections.emptyList(), selected);
                 okhttp3.Response response = client.newCall(new okhttp3.Request.Builder().url("http://target.invalid:17/data").build()).execute()) {
                assertEquals(200, response.code()); assertEquals("ok", response.body().string());
            }
            String first = server.requests.poll(2, TimeUnit.SECONDS), authenticated = server.requests.poll(2, TimeUnit.SECONDS);
            assertNotNull(first); assertNotNull(authenticated);
            assertTrue(authenticated.startsWith("GET http://target.invalid:17/data "));
            assertTrue(authenticated.toLowerCase().contains("\r\nx-policy: selected\r\n"));
            assertTrue(authenticated.toLowerCase().contains("\r\nproxy-authorization: basic "));
            assertFalse(authenticated.toLowerCase().contains("\r\nauthorization:"));
            try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration,
                    Collections.singletonList("target.invalid=127.0.0.1"), ConfigurationNetworkPolicy.SYSTEM);
                 okhttp3.Response response = client.newCall(new okhttp3.Request.Builder().url("http://target.invalid:" + server.port() + "/direct").build()).execute()) {
                assertEquals(200, response.code()); assertEquals("ok", response.body().string());
            }
            String direct = server.requests.poll(2, TimeUnit.SECONDS);
            assertNotNull(direct); assertTrue(direct.startsWith("GET /direct "));
            assertFalse(direct.toLowerCase().contains("\r\nx-policy:"));
            assertFalse(direct.toLowerCase().contains("\r\nproxy-authorization:"));
        }
        }
    }
    @Test public void hostDownloadsKeepPlatformTLSVerification() {
        okhttp3.OkHttpClient system = new okhttp3.OkHttpClient(), host = OkHttp.hostBuilder().build();
        assertSame(system.hostnameVerifier(), host.hostnameVerifier());
        assertNotSame(OkHttp.client().hostnameVerifier(), host.hostnameVerifier());
        assertTrue(host.x509TrustManager().getAcceptedIssuers().length > 0);
    }
    @Test public void failedSelectedDNSDoesNotFallBackToSystemResolver() throws Exception {
        ConfigurationNetworkPolicy dns = ConfigurationNetworkPolicy.parse(new JSONObject().put("doh",
                new JSONObject().put("url", "https://127.0.0.1:9/dns-query").put("ips", new JSONArray().put("127.0.0.1"))));
        try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, Collections.emptyList(), dns)) {
            try { OkHttp.dns().lookup("localhost"); fail("Selected DNS failure fell back to system"); }
            catch (UnknownHostException expected) { }
        }
        try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM)) {
            assertFalse(OkHttp.dns().lookup("localhost").isEmpty());
        }
    }
    @Test public void changingDNSCannotReuseAnIdleConnectionFromThePreviousPolicy() throws Exception {
        ConfigurationNetworkPolicy dns = ConfigurationNetworkPolicy.parse(new JSONObject().put("doh",
                new JSONObject().put("url", "https://127.0.0.1:9/dns-query").put("ips", new JSONArray().put("127.0.0.1"))));
        for (okhttp3.OkHttpClient client : Arrays.asList(OkHttp.client(), OkHttp.hostBuilder().build())) {
            try (HTTPFixture server = new HTTPFixture(true)) {
                okhttp3.Request request = new okhttp3.Request.Builder().url("http://localhost:" + server.port() + "/keep").build();
                try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, Collections.emptyList(), ConfigurationNetworkPolicy.SYSTEM);
                     okhttp3.Response response = client.newCall(request).execute()) {
                    assertEquals("ok", response.body().string());
                }
                assertEquals(1, client.connectionPool().idleConnectionCount());
                try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, Collections.emptyList(), dns)) {
                    assertEquals(0, client.connectionPool().idleConnectionCount());
                    try (okhttp3.Response response = client.newCall(request).execute()) { fail("Old connection bypassed selected DNS"); }
                    catch (UnknownHostException expected) { }
                }
            }
        }
    }
    @Test public void changingPolicyClosesTheOldLiveSubscriptionExactlyOnce() throws Exception {
        ConfigurationNetworkPolicy a = ConfigurationNetworkPolicy.parse(headers("a")), b = ConfigurationNetworkPolicy.parse(headers("b"));
        BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.bind(request(a), "fixture");
        LiveDanmakuRegistry live = new LiveDanmakuRegistry(); String token = UUID.randomUUID().toString();
        AtomicInteger closed = new AtomicInteger(); CountDownLatch started = new CountDownLatch(1);
        live.open(token, owner, entry -> entry.subscribe(emit -> { started.countDown(); return () -> closed.incrementAndGet(); }));
        assertTrue(started.await(2, TimeUnit.SECONDS));
        live.beforeInvoke(configuration, owner.hosts, b, owner.jarKey, false);
        assertEquals(1, closed.get()); assertTrue(live.poll(token, owner).getBoolean("closed"));
        live.close(token, owner); assertEquals(1, closed.get());
    }

    @Test public void realProxyCallbackClosesConflictingLiveLeaseBeforeSwitchingPolicy() throws Exception {
        DexSpiderRegistry registry = DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext());
        java.lang.reflect.Field field = DexSpiderRegistry.class.getDeclaredField("liveDanmaku"); field.setAccessible(true);
        LiveDanmakuRegistry live = (LiveDanmakuRegistry) field.get(registry);
        ConfigurationNetworkPolicy a = ConfigurationNetworkPolicy.parse(headers("a")), b = ConfigurationNetworkPolicy.parse(headers("b"));
        BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.bind(request(a), "fixture");
        BridgeProviderOwnerRegistry.Binding next = BridgeProviderOwnerRegistry.bind(request(b), "fixture");
        String token = UUID.randomUUID().toString(); AtomicInteger closed = new AtomicInteger();
        CountDownLatch started = new CountDownLatch(1); ExecutorService worker = Executors.newSingleThreadExecutor();
        try {
            live.open(token, owner, entry -> {
                try (ConfigurationHostPolicy.Lease ignored = runtimePolicy.acquire(configuration, owner.hosts, a)) {
                    entry.subscribe(emit -> { started.countDown(); return () -> closed.incrementAndGet(); });
                }
            });
            assertTrue(started.await(2, TimeUnit.SECONDS));
            Future<Object[]> callback = worker.submit(() -> registry.proxy(next, Collections.singletonMap("do", "jar")));
            assertNull(callback.get(3, TimeUnit.SECONDS));
            assertEquals(1, closed.get()); assertTrue(live.poll(token, owner).getBoolean("closed"));
        } finally { live.close(token, owner); worker.shutdownNow(); }
    }

    @Test public void policyWriterHasABoundedWaitWithoutChangingTheActivePolicy() throws Exception {
        ConfigurationNetworkPolicy a = ConfigurationNetworkPolicy.parse(headers("a")), b = ConfigurationNetworkPolicy.parse(headers("b"));
        AtomicReference<ConfigurationNetworkPolicy> active = new AtomicReference<>();
        ConfigurationHostPolicy policy = new ConfigurationHostPolicy(hosts -> { }, active::set);
        ExecutorService worker = Executors.newSingleThreadExecutor();
        try {
            try (ConfigurationHostPolicy.Lease held = policy.acquire(configuration, Collections.emptyList(), a)) {
                Future<Boolean> result = worker.submit(() -> {
                    try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, Collections.emptyList(), b)) { return false; }
                    catch (IllegalStateException expected) { return true; }
                });
                assertTrue(result.get(7, TimeUnit.SECONDS));
                assertEquals(a, active.get());
            }
            try (ConfigurationHostPolicy.Lease ignored = policy.acquire(configuration, Collections.emptyList(), b)) { assertEquals(b, active.get()); }
        } finally { worker.shutdownNow(); }
    }

    private static final class HTTPFixture implements AutoCloseable {
        final BlockingQueue<String> requests = new LinkedBlockingQueue<>();
        final ServerSocket server = new ServerSocket(0);
        final Thread thread;
        HTTPFixture() throws Exception { this(false); }
        HTTPFixture(boolean keepAlive) throws Exception {
            server.setSoTimeout(1000);
            thread = new Thread(() -> {
                while (!server.isClosed()) {
                    try (Socket socket = server.accept()) {
                        socket.setSoTimeout(3000);
                        BufferedReader input = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
                        do {
                        String line = input.readLine(); if (line == null) break;
                        StringBuilder request = new StringBuilder(line).append("\r\n");
                        while ((line = input.readLine()) != null && !line.isEmpty()) request.append(line).append("\r\n");
                        String captured = request.toString(); requests.add(captured);
                        boolean challenge = captured.startsWith("GET http://") && !captured.toLowerCase().contains("\r\nproxy-authorization:");
                        String response = challenge ? "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"fixture\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                                : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok";
                        if (keepAlive) response = response.replace("Connection: close", "Connection: keep-alive");
                        socket.getOutputStream().write(response.getBytes(StandardCharsets.UTF_8));
                        socket.getOutputStream().flush();
                        } while (keepAlive && !server.isClosed());
                    } catch (SocketTimeoutException ignored) { }
                    catch (Exception error) { if (!server.isClosed()) throw new RuntimeException(error); }
                }
            }, "OKVideo-network-policy-fixture");
            thread.setDaemon(true); thread.start();
        }
        int port() { return server.getLocalPort(); }
        @Override public void close() throws Exception { server.close(); thread.join(2000); }
    }
}
