package com.github.catvod.net;

import org.junit.Test;
import static org.junit.Assert.*;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicInteger;

public class NetHostCompatibilityTest {
    @Test public void networkFacadeExecutesRequestsAndCloses() throws Exception {
        java.net.ServerSocket server = new java.net.ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1"));
        java.util.concurrent.ExecutorService worker = java.util.concurrent.Executors.newSingleThreadExecutor();
        java.util.concurrent.Future<?> served = worker.submit(() -> {
            try (java.net.Socket socket = server.accept()) {
                java.io.BufferedReader reader = new java.io.BufferedReader(new java.io.InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
                String line;
                while ((line = reader.readLine()) != null && !line.isEmpty()) { }
                socket.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: 16\r\nConnection: close\r\n\r\nfixture-response".getBytes(StandardCharsets.UTF_8));
            } catch (Exception error) { throw new RuntimeException(error); }
        });
        Net net = new Net(new okhttp3.OkHttpClient(), null);
        try {
            assertEquals("fixture-response", net.get("http://127.0.0.1:" + server.getLocalPort() + "/fixture"));
            served.get(3, java.util.concurrent.TimeUnit.SECONDS);
            net.close();
            try { net.sleep(1); fail("Closed owner must reject further work"); }
            catch (java.io.InterruptedIOException expected) { }
        } finally { net.close(); server.close(); worker.shutdownNow(); }
    }

    @Test public void cacheAndOldSpiderABIRemainFunctional() throws Exception {
        Net net = new Net(new okhttp3.OkHttpClient(), null);
        AtomicInteger calls = new AtomicInteger();
        try {
            assertEquals("\"one\"", net.cached("fixture", "{\"ttl\":60000}", () -> { calls.incrementAndGet(); return "\"one\""; }));
            assertEquals("\"one\"", net.cached("fixture", "{\"ttl\":60000}", () -> { calls.incrementAndGet(); return "\"two\""; }));
            assertEquals(1, calls.get());
            assertNotNull(com.github.catvod.crawler.Spider.class.getMethod("client"));
            assertNotNull(com.github.catvod.crawler.Spider.class.getField("net"));
            assertNotNull(com.github.catvod.crawler.Spider.class.getField("local"));
            assertTrue(AutoCloseable.class.isAssignableFrom(com.github.catvod.crawler.Spider.class));
        } finally { net.close(); }
    }
}
