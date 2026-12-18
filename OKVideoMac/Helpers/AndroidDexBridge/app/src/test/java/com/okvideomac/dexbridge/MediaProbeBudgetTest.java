package com.okvideomac.dexbridge;

import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.Test;
import static org.junit.Assert.*;

public class MediaProbeBudgetTest {
    @Test public void semanticMediaFailureSurvivesTheGatewayWithoutRetryingProviderActions() {
        for (String reason : new String[]{"non_media_response", "empty_playback_address", "invalid_range_response"}) {
            assertEquals(reason, new MediaProbeBudget.ResponseFailure(200, reason, false).terminalReason());
        }
        assertNull(new MediaProbeBudget.ResponseFailure(503, "non_media_response", true).terminalReason());
        assertNull(new MediaProbeBudget.ResponseFailure(403, "non_media_response", false).terminalReason());
        assertEquals("invalid_range_response", new MediaProbeBudget.ResponseFailure(200, "untrusted\r\ntext", false).terminalReason());
    }
    @Test public void briefOverlapQueuesWithinBudgetAndExpiredReadsNeverStart() throws Exception {
        ExecutorService callers = Executors.newFixedThreadPool(6);
        CountDownLatch occupied = new CountDownLatch(4), release = new CountDownLatch(1);
        List<Future<Object[]>> pending = new ArrayList<>();
        AtomicInteger expiredCalls = new AtomicInteger();
        try {
            for (int i = 0; i < 4; i++) pending.add(callers.submit(() ->
                MediaProbeBudget.open(range -> {
                    occupied.countDown();
                    assertTrue(release.await(5, TimeUnit.SECONDS));
                    return response();
                }, "bytes=0-", System.nanoTime() + TimeUnit.SECONDS.toNanos(5))));
            assertTrue(occupied.await(2, TimeUnit.SECONDS));
            Future<Object[]> next = callers.submit(() -> MediaProbeBudget.open(range -> response(),
                    "bytes=1-", System.nanoTime() + TimeUnit.SECONDS.toNanos(3)));
            // Saturation must wait for a slot, not immediately fail a playable file.
            try { next.get(100, TimeUnit.MILLISECONDS); fail("Expected bounded waiting"); }
            catch (TimeoutException expected) { }
            Future<Object[]> expired = callers.submit(() -> MediaProbeBudget.open(range -> {
                expiredCalls.incrementAndGet(); return response();
            }, "bytes=2-", System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(50)));
            try { expired.get(1, TimeUnit.SECONDS); fail("Deadline must include queue time"); }
            catch (ExecutionException expected) { assertTrue(expected.getCause() instanceof TimeoutException); }
            release.countDown();
            for (Future<Object[]> p : pending) ((InputStream)p.get(2, TimeUnit.SECONDS)[2]).close();
            ((InputStream)next.get(2, TimeUnit.SECONDS)[2]).close();
            assertEquals(0, expiredCalls.get());
        } finally { release.countDown(); callers.shutdownNow(); }
    }

    @Test public void dnsAndTlsStopProbesWhileTemporaryReadsMayRecoverOnce() throws Exception {
        for (IOException cause : new IOException[]{new java.net.UnknownHostException(),
                new javax.net.ssl.SSLException("fixture"), new java.net.SocketTimeoutException(), new EOFException()}) {
            AtomicInteger calls = new AtomicInteger();
            PrefixedIsoMedia.Source source = range -> {
                if (calls.getAndIncrement() == 0) throw cause;
                return response();
            };
            long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(4);
            if (cause instanceof java.net.UnknownHostException || cause instanceof javax.net.ssl.SSLException) {
                ExecutionException rejected = assertThrows(ExecutionException.class,
                        () -> MediaProbeBudget.read(source, 0, 1, false, deadline));
                assertSame(cause, rejected.getCause());
                assertEquals(1, calls.get());
            } else {
                assertArrayEquals(new byte[]{1}, MediaProbeBudget.read(source, 0, 1, false, deadline));
                assertEquals(2, calls.get());
            }
        }
    }

    private static Object[] response() {
        return new Object[]{206, "video/mp4", new ByteArrayInputStream(new byte[]{1})};
    }
}
