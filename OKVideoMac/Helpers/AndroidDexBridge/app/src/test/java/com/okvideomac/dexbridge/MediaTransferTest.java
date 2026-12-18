package com.okvideomac.dexbridge;

import java.io.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.Test;
import static org.junit.Assert.*;

public class MediaTransferTest {
    @Test public void publishesShortPacketsWithoutReadingPastRequestedEnd() throws Exception {
        AtomicInteger consumed = new AtomicInteger();
        InputStream input = new InputStream() {
            public int read() { throw new AssertionError(); }
            public int read(byte[] bytes, int offset, int count) {
                int n = Math.min(137, count);
                for (int i = 0; i < n; i++) bytes[offset+i] = (byte)consumed.getAndIncrement();
                return n;
            }
        };
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        MediaProbeBudget.transfer(input, 131111, (bytes, count) -> output.write(bytes, 0, count));
        assertEquals(131111, consumed.get());
        byte[] bytes = output.toByteArray();
        for (int i = 0; i < bytes.length; i++) assertEquals((byte)i, bytes[i]);
    }

    @Test public void cancellationClosesOwnedBodyAndStopsBlockedRead() throws Exception {
        CountDownLatch entered = new CountDownLatch(1), closed = new CountDownLatch(1);
        InputStream input = new InputStream() {
            public int read() { throw new AssertionError(); }
            public int read(byte[] bytes, int offset, int count) throws IOException {
                entered.countDown();
                try { closed.await(); return -1; }
                catch (InterruptedException e) { throw new InterruptedIOException(); }
            }
            public void close() { closed.countDown(); }
        };
        ExecutorService caller = Executors.newSingleThreadExecutor();
        try {
            Future<?> transfer = caller.submit(() -> {
                try { MediaProbeBudget.transfer(input, 1024, (bytes, count) -> fail("No data was sent")); }
                catch (Exception expected) { }
            });
            assertTrue(entered.await(2, TimeUnit.SECONDS));
            transfer.cancel(true);
            assertTrue(closed.await(2, TimeUnit.SECONDS));
            // A canceled response cannot exhaust the shared reader pool.
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            MediaProbeBudget.transfer(new ByteArrayInputStream(new byte[]{7}), 1,
                    (bytes, count) -> output.write(bytes, 0, count));
            assertArrayEquals(new byte[]{7}, output.toByteArray());
        } finally { caller.shutdownNow(); }
    }
}
