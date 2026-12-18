package com.okvideomac.dexbridge;

import java.io.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import org.junit.Test;
import static org.junit.Assert.*;

public class ProgressiveMediaRangeTest {
    @Test public void queuedAdjacentWindowReusesResponseThatFinishesWhileWaiting() throws Exception {
        long length = 5L * ProgressiveMediaRange.WINDOW;
        CountDownLatch finishFirst = new CountDownLatch(1), firstWaiting = new CountDownLatch(1);
        CountDownLatch finishOther = new CountDownLatch(1), otherWaiting = new CountDownLatch(1);
        AtomicInteger opens = new AtomicInteger();
        ExecutorService caller = Executors.newSingleThreadExecutor();
        PrefixedIsoMedia.Source source = range -> {
            opens.incrementAndGet();
            long start = VirtualMediaRange.requestedRange(range)[0];
            assertTrue("The queued neighbor should reuse its predecessor", start == 0 || start == 3L * ProgressiveMediaRange.WINDOW);
            return new Object[]{206, "video/mp4", new FilterInputStream(patterned(start, length)) {
                long consumed;
                public int read(byte[] b, int off, int count) throws IOException {
                    try {
                        if (start == 0 && consumed == 3L * 1024 * 1024) {
                            firstWaiting.countDown(); finishFirst.await();
                        } else if (start != 0 && consumed == ProgressiveMediaRange.CHUNK) {
                            otherWaiting.countDown(); finishOther.await();
                        }
                    } catch (InterruptedException e) { throw new InterruptedIOException(); }
                    int n = super.read(b, off, count); if (n > 0) consumed += n; return n;
                }
            }};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream first = cache.open(0, length - 1, source);
             InputStream other = cache.open(3L * ProgressiveMediaRange.WINDOW, length - 1, source);
             InputStream neighbor = cache.open(ProgressiveMediaRange.WINDOW, length - 1, source)) {
            assertEquals(3 * 1024 * 1024, first.readNBytes(3 * 1024 * 1024).length);
            assertTrue(firstWaiting.await(2, TimeUnit.SECONDS));
            assertTrue(other.read() >= 0); assertTrue(otherWaiting.await(2, TimeUnit.SECONDS));
            Future<Integer> next = caller.submit(() -> neighbor.read());
            try { next.get(100, TimeUnit.MILLISECONDS); fail("Both response slots are still active"); }
            catch (TimeoutException expected) { }
            finishFirst.countDown();
            assertEquals((int)((ProgressiveMediaRange.WINDOW * 31L + 7) % 251), (int)next.get(2, TimeUnit.SECONDS));
            assertEquals(2, opens.get());
        } finally { finishFirst.countDown(); finishOther.countDown(); caller.shutdownNow(); }
    }

    @Test public void idleAndActiveProviderResponsesShareOneGlobalLimit() throws Exception {
        AtomicInteger active = new AtomicInteger(), maximum = new AtomicInteger();
        java.util.List<ProgressiveMediaRange> owners = new java.util.ArrayList<>();
        java.util.List<InputStream> readers = new java.util.ArrayList<>();
        long length = 2L * ProgressiveMediaRange.WINDOW;
        try {
            for (int i = 0; i < 4; i++) {
                CountDownLatch parked = new CountDownLatch(1);
                ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length, event -> parked.countDown());
                owners.add(cache);
                InputStream input = cache.open(0, length - 1, range -> {
                    maximum.accumulateAndGet(active.incrementAndGet(), Math::max);
                    return new Object[]{206, "video/mp4", new FilterInputStream(patterned(0, length)) {
                        final AtomicBoolean closed = new AtomicBoolean();
                        public void close() { if (closed.compareAndSet(false, true)) active.decrementAndGet(); }
                    }};
                });
                readers.add(input);
                assertEquals(ProgressiveMediaRange.WINDOW, input.readNBytes(ProgressiveMediaRange.WINDOW).length);
                assertTrue(parked.await(2, TimeUnit.SECONDS));
            }
            assertTrue("Provider buffering must be bounded across owners", maximum.get() <= 2);
        } finally {
            for (InputStream input : readers) input.close();
            for (ProgressiveMediaRange cache : owners) cache.close();
        }
        assertEquals(0, active.get());
    }

    @Test public void responseEndingAtWindowBoundaryReopensOnlyTheNextCoordinate() throws Exception {
        long length = 2L * ProgressiveMediaRange.WINDOW;
        AtomicInteger opens = new AtomicInteger();
        PrefixedIsoMedia.Source source = range -> {
            int call = opens.getAndIncrement();
            long start = VirtualMediaRange.requestedRange(range)[0];
            assertEquals(call * (long)ProgressiveMediaRange.WINDOW, start);
            return new Object[]{206, "video/mp4", patterned(start, start + ProgressiveMediaRange.WINDOW)};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream input = cache.open(0, length - 1, source)) {
            byte[] buffer = new byte[32 * 1024]; long position = 0;
            for (int n; (n = input.read(buffer)) >= 0;) {
                for (int i = 0; i < n; i++) assertEquals((byte)((position++ * 31 + 7) % 251), buffer[i]);
            }
            assertEquals(length, position);
            assertEquals(2, opens.get());
        }
    }

    @Test public void partialContinuationFailureIsNotHiddenByReopening() throws Exception {
        long length = 2L * ProgressiveMediaRange.WINDOW;
        AtomicInteger opens = new AtomicInteger();
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream input = cache.open(0, length - 1, range -> {
                 opens.incrementAndGet();
                 return new Object[]{206, "video/mp4", patterned(0, ProgressiveMediaRange.WINDOW + 17)};
             })) {
            try { input.transferTo(OutputStream.nullOutputStream()); fail("Truncation must remain an error"); }
            catch (EOFException expected) { }
            assertEquals(1, opens.get());
        }
    }

    @Test public void continuationReopenPreservesAuthorizationFailureWithoutRetry() throws Exception {
        AtomicInteger opens = new AtomicInteger(), rejectedClosed = new AtomicInteger();
        long length = 2L * ProgressiveMediaRange.WINDOW;
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream input = cache.open(0, length - 1, range -> {
                 if (opens.getAndIncrement() == 0)
                     return new Object[]{206, "video/mp4", patterned(0, ProgressiveMediaRange.WINDOW)};
                 return new Object[]{401, "text/plain", new ByteArrayInputStream(new byte[0]) {
                     public void close() { rejectedClosed.incrementAndGet(); }
                 }};
             })) {
            try { input.transferTo(OutputStream.nullOutputStream()); fail("Authorization failure must survive"); }
            catch (MediaProbeBudget.ResponseFailure expected) {
                assertEquals(401, expected.status); assertFalse(expected.retryable);
            }
            assertEquals(2, opens.get());
        }
        assertTrue(rejectedClosed.get() > 0);
    }

    @Test public void closingDiscardedResponseDoesNotHoldTheCacheLock() throws Exception {
        CountDownLatch parked = new CountDownLatch(1), closing = new CountDownLatch(1), releaseClose = new CountDownLatch(1);
        AtomicInteger opens = new AtomicInteger();
        ExecutorService caller = Executors.newFixedThreadPool(2);
        long length = 2L * ProgressiveMediaRange.WINDOW;
        PrefixedIsoMedia.Source source = range -> {
            boolean first = opens.getAndIncrement() == 0;
            long start = VirtualMediaRange.requestedRange(range)[0];
            return new Object[]{206, "video/mp4", new FilterInputStream(patterned(start, length)) {
                public void close() throws IOException {
                    if (first) {
                        closing.countDown();
                        try { releaseClose.await(3, TimeUnit.SECONDS); }
                        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
                    }
                }
            }};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length, event -> parked.countDown());
             InputStream anchor = cache.open(0, length - 1, source)) {
            assertEquals(ProgressiveMediaRange.WINDOW, anchor.readNBytes(ProgressiveMediaRange.WINDOW).length);
            assertTrue(parked.await(2, TimeUnit.SECONDS));
            Future<?> cleared = caller.submit(cache::clear);
            assertTrue(closing.await(2, TimeUnit.SECONDS));
            Future<Integer> next = caller.submit(() -> {
                try (InputStream input = cache.open(0, 0, source)) { return input.read(); }
            });
            assertEquals(7, (int)next.get(1, TimeUnit.SECONDS));
            releaseClose.countDown(); cleared.get(2, TimeUnit.SECONDS);
        } finally { releaseClose.countDown(); caller.shutdownNow(); }
    }

    private static InputStream patterned(long start, long end) {
        return new InputStream() {
            long position = start;
            public int read() { throw new AssertionError(); }
            public int read(byte[] b, int off, int count) {
                if (position == end) return -1;
                int n = (int)Math.min(count, end - position);
                for (int i = 0; i < n; i++) b[off+i] = (byte)((position++ * 31 + 7) % 251);
                return n;
            }
        };
    }

    @Test public void adjacentWindowsReuseTheAlreadyOpenResponse() throws Exception {
        long length = 3L * ProgressiveMediaRange.WINDOW;
        AtomicInteger opens = new AtomicInteger(), closes = new AtomicInteger();
        PrefixedIsoMedia.Source source = range -> {
            opens.incrementAndGet(); long offset = VirtualMediaRange.requestedRange(range)[0];
            return new Object[]{206, "video/mp4", new InputStream() {
                long position = offset;
                public int read() { throw new AssertionError(); }
                public int read(byte[] b, int off, int count) {
                    if (position == length) return -1;
                    int n = (int)Math.min(count, length - position);
                    for (int i = 0; i < n; i++) b[off+i] = (byte)((position++ * 31 + 7) % 251);
                    return n;
                }
                public void close() { closes.incrementAndGet(); }
            }};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream input = cache.open(0, length - 1, source)) {
            byte[] bytes = new byte[32 * 1024]; long position = 0;
            for (int n; (n = input.read(bytes)) >= 0;) {
                for (int i = 0; i < n; i++) assertEquals((byte)((position++ * 31 + 7) % 251), bytes[i]);
            }
            assertEquals(length, position);
            assertEquals("A window boundary must not reopen an otherwise healthy response", 1, opens.get());
        }
        assertEquals(1, closes.get());
    }

    @Test public void idleWindowResponseClosesWhenLastReaderLeaves() throws Exception {
        CountDownLatch closed = new CountDownLatch(1);
        long length = 2L * ProgressiveMediaRange.WINDOW;
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length)) {
            try (InputStream input = cache.open(0, length - 1, range -> new Object[]{206, "video/mp4", new InputStream() {
                long position;
                public int read() { throw new AssertionError(); }
                public int read(byte[] b, int off, int count) {
                    int n = (int)Math.min(count, length-position);
                    if (n == 0) return -1;
                    java.util.Arrays.fill(b, off, off+n, (byte)42); position += n; return n;
                }
                public void close() { closed.countDown(); }
            }})) {
                assertEquals(ProgressiveMediaRange.WINDOW, input.readNBytes(ProgressiveMediaRange.WINDOW).length);
                assertEquals("The open-ended response should remain reusable while its owner is attached", 1, closed.getCount());
            }
            assertTrue(closed.await(2, TimeUnit.SECONDS));
        }
    }

    @Test public void laterSmallPacketsArePublishedBeforeTheBlockFills() throws Exception {
        CountDownLatch blocked = new CountDownLatch(1);
        CountDownLatch releaseSecond = new CountDownLatch(1);
        ExecutorService caller = Executors.newSingleThreadExecutor();
        InputStream origin = new InputStream() {
            int reads;
            public int read() { throw new AssertionError(); }
            public int read(byte[] b, int off, int len) throws IOException {
                try {
                    if (reads++ == 0) { b[off] = 42; return 1; }
                    if (reads == 2) { releaseSecond.await(); b[off] = 43; return 1; }
                    blocked.countDown(); new CountDownLatch(1).await();
                    throw new AssertionError();
                } catch (InterruptedException e) { throw new InterruptedIOException(); }
            }
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), 1024);
             InputStream input = cache.open(0, 1023, range -> new Object[]{206, "video/mp4", origin})) {
            assertEquals(42, input.read());
            releaseSecond.countDown();
            Future<Integer> second = caller.submit(() -> input.read());
            assertTrue(blocked.await(2, TimeUnit.SECONDS));
            assertEquals(43, (int)second.get(1, TimeUnit.SECONDS));
        } finally { caller.shutdownNow(); }
    }

    @Test public void steadySlowTransferOutlivesOpeningBudgetWithoutReopening() throws Exception {
        int length = 17 * ProgressiveMediaRange.CHUNK;
        AtomicInteger opens = new AtomicInteger();
        AtomicBoolean closed = new AtomicBoolean();
        PrefixedIsoMedia.Source source = range -> {
            opens.incrementAndGet();
            return new Object[]{206, "video/mp4", new InputStream() {
                int position;
                public int read() { throw new AssertionError(); }
                public int read(byte[] b, int off, int count) throws IOException {
                    if (position == length) return -1;
                    try { Thread.sleep(800); }
                    catch (InterruptedException e) { throw new InterruptedIOException(); }
                    int n = Math.min(count, length - position);
                    for (int i = 0; i < n; i++) b[off + i] = (byte)((position++ * 31 + 7) % 251);
                    return n;
                }
                public void close() { closed.set(true); }
            }};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length);
             InputStream input = cache.open(0, length - 1, source)) {
            byte[] result = input.readAllBytes();
            assertEquals(length, result.length);
            for (int i = 0; i < length; i++) assertEquals((byte)((i * 31 + 7) % 251), result[i]);
            assertEquals("A healthy slow response must not be opened again", 1, opens.get());
        }
        assertTrue(closed.get());
    }

    @Test public void availableBytesReachPlayerBeforeWholeWindowCompletes() throws Exception {
        CountDownLatch blocked = new CountDownLatch(1), cancelled = new CountDownLatch(1);
        AtomicInteger opens = new AtomicInteger();
        InputStream origin = new InputStream() {
            int reads;
            public int read() { throw new AssertionError(); }
            public int read(byte[] b, int off, int len) throws IOException {
                if (reads++ == 0) { b[off] = 42; return 1; }
                blocked.countDown();
                try { new CountDownLatch(1).await(4, TimeUnit.SECONDS); throw new IOException("not canceled"); }
                catch (InterruptedException expected) { cancelled.countDown(); throw new InterruptedIOException(); }
            }
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), 8*1024*1024)) {
            PrefixedIsoMedia.Source source = r -> { opens.incrementAndGet(); return new Object[]{206,"video/mp4",origin}; };
            InputStream first = cache.open(0, 100, source), second = cache.open(0, 100, source);
            assertEquals(42, first.read()); assertTrue(blocked.await(1, TimeUnit.SECONDS));
            first.close(); assertEquals(42, second.read()); assertEquals(1, opens.get());
            assertEquals(1, cancelled.getCount()); // second reader still owns work
            second.close(); assertTrue(cancelled.await(2, TimeUnit.SECONDS));
        }
    }

    @Test public void alternatingDistantReadersReuseWindowsAndKeepExactBytes() throws Exception {
        long length = 9L * 1024 * 1024;
        AtomicInteger opens = new AtomicInteger();
        PrefixedIsoMedia.Source source = range -> {
            opens.incrementAndGet(); long offset = VirtualMediaRange.requestedRange(range)[0];
            InputStream data = new InputStream() {
                long position = offset;
                public int read() { return position == length ? -1 : (int)((position++ * 31 + 7) % 251); }
                public int read(byte[] b, int off, int len) {
                    if (position == length) return -1;
                    int n = (int)Math.min(2048, Math.min(len, length-position));
                    for(int i=0;i<n;i++) b[off+i]=(byte)((position++*31+7)%251);
                    return n;
                }
            };
            return new Object[]{206,"video/mp4",data};
        };
        try (ProgressiveMediaRange cache = new ProgressiveMediaRange(new Object(), length)) {
            // Keep one reader attached across the interleaving, as a decoder
            // owns a media session while alternating track positions.
            try (InputStream anchor = cache.open(0,length-1,source)) {
                assertEquals(7,anchor.read());
                for (int i=0;i<80;i++) {
                    long start = (i%2 == 0 ? 0 : 5L*1024*1024) + i*1024;
                    try(InputStream in=cache.open(start,start+1023,source)) {
                        byte[] data=in.readAllBytes();assertEquals(1024,data.length);
                        for(int n=0;n<data.length;n++)assertEquals((byte)(((start+n)*31+7)%251),data[n]);
                    }
                }
                assertEquals(2,opens.get());
            }
        }
    }

    @Test public void invalidationWakesWaitingReaderAndClosesLateSource() throws Exception {
        CountDownLatch entered=new CountDownLatch(1), interrupted=new CountDownLatch(1);
        ExecutorService caller=Executors.newSingleThreadExecutor();
        try(ProgressiveMediaRange cache=new ProgressiveMediaRange(new Object(),100)) {
            InputStream input=cache.open(0,99,range->{
                entered.countDown();
                try { new CountDownLatch(1).await(5,TimeUnit.SECONDS); }
                catch(InterruptedException e){interrupted.countDown();throw e;}
                throw new IOException("cancel did not arrive");
            });
            Future<?> reading=caller.submit(()->{try{input.read();fail();}catch(IOException expected){} });
            assertTrue(entered.await(2,TimeUnit.SECONDS));cache.close();reading.get(2,TimeUnit.SECONDS);
            assertTrue(interrupted.await(2,TimeUnit.SECONDS));input.close();
        } finally {caller.shutdownNow();}
    }
}
