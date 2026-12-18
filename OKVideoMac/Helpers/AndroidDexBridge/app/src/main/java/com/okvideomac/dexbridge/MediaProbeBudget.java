package com.okvideomac.dexbridge;

import java.io.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;

/** One monotonic budget for a probe, including reads of the original response.
 * Timeout closes the read: partially consumed bytes must never be replayed as
 * a complete header. Late provider returns are closed by the worker. */
final class MediaProbeBudget {
    private static final ThreadPoolExecutor READS = new ThreadPoolExecutor(4, 4, 30,
            TimeUnit.SECONDS, new ArrayBlockingQueue<>(16), runnable -> {
                Thread thread = new Thread(runnable, "media-proof");
                thread.setDaemon(true);
                return thread;
            });
    static { READS.allowCoreThreadTimeOut(true); }

    /** One progressive read publishes bytes as soon as the source has them. */
    static byte[] chunk(InputStream input, int count, long deadline) throws Exception {
        return await(() -> {
            byte[] bytes = new byte[count];
            int n = input.read(bytes);
            return n < 0 ? new byte[0] : java.util.Arrays.copyOf(bytes, n);
        }, new AtomicReference<>(input), deadline);
    }

    interface ChunkConsumer { void accept(byte[] bytes, int count) throws IOException; }

    /** One worker per response, rather than a future/queue handoff per packet.
     * Publish each short read immediately. A moving idle deadline still closes
     * a stalled body, and cancellation owns this response only. */
    static void transfer(InputStream input, long count, ChunkConsumer publish) throws Exception {
        java.util.concurrent.atomic.AtomicLong progress = new java.util.concurrent.atomic.AtomicLong(System.nanoTime());
        Future<?> future;
        try {
            future = READS.submit(() -> {
                byte[] bytes = new byte[64 * 1024];
                long remaining = count;
                while (remaining > 0) {
                    if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException("Media range interrupted");
                    int n = input.read(bytes, 0, (int)Math.min(bytes.length, remaining));
                    if (n < 0) throw new EOFException("Media range truncated");
                    if (n == 0) continue;
                    publish.accept(bytes, n);
                    remaining -= n;
                    progress.set(System.nanoTime());
                }
                return null;
            });
        } catch (RejectedExecutionException busy) {
            close(input); throw new IOException("Media read capacity exhausted", busy);
        }
        try {
            for (;;) {
                long remaining = TimeUnit.SECONDS.toNanos(12) - (System.nanoTime() - progress.get());
                if (remaining <= 0) throw new TimeoutException("Media range idle timeout");
                try { future.get(remaining, TimeUnit.NANOSECONDS); return; }
                catch (TimeoutException elapsed) {
                    if (System.nanoTime() - progress.get() >= TimeUnit.SECONDS.toNanos(12)) throw elapsed;
                }
            }
        } catch (ExecutionException failure) {
            Throwable cause = failure.getCause();
            if (cause instanceof Exception) throw (Exception)cause;
            throw new IOException("Media range read failed", cause);
        } finally {
            if (!future.isDone()) { future.cancel(true); READS.purge(); close(input); }
        }
    }

    // Opening a remote stream and receiving its first body bytes are distinct.
    // Preserve those bytes even if connecting used the optional proof budget.
    // Every recognizer shares the same absolute cap for the initial request.
    static long headerDeadline(long started) {
        return Math.min(started + TimeUnit.SECONDS.toNanos(24),
                System.nanoTime() + TimeUnit.SECONDS.toNanos(12));
    }

    static byte[] preserve(Object[] raw, int count, long deadline) throws IOException {
        InputStream original = (InputStream) raw[2];
        try {
            byte[] bytes = await(() -> PrefixedIsoMedia.take(original, count),
                    new AtomicReference<>(original), deadline);
            raw[2] = new SequenceInputStream(new ByteArrayInputStream(bytes), original);
            return bytes;
        } catch (Exception failure) {
            close(original);
            if (failure instanceof InterruptedException) Thread.currentThread().interrupt();
            Throwable cause=failure instanceof ExecutionException ? failure.getCause() : failure;
            if(cause instanceof IOException)throw (IOException)cause;
            throw new IOException("Media header read failed or exceeded its time budget", failure);
        }
    }

    static byte[] read(PrefixedIsoMedia.Source source, long offset, int count,
            boolean openEnded, long deadline) throws Exception {
        try (Read pending = start(source, offset, count, openEnded, deadline, 2)) {
            return pending.get(deadline);
        }
    }

    static byte[] readOnce(PrefixedIsoMedia.Source source, long offset, int count,
            boolean openEnded, long deadline) throws Exception {
        try (Read pending = start(source, offset, count, openEnded, deadline, 1)) {
            return pending.get(deadline);
        }
    }

    /** Independent overlap and EOF observations share one deadline. Each read
     * may repeat once; neither retries a user action or extends the budget. */
    static byte[][] pair(PrefixedIsoMedia.Source source, long tail, long deadline) throws Exception {
        return pair(source, tail, 4097, deadline);
    }

    static byte[][] pair(PrefixedIsoMedia.Source source, long tail, int tailCount, long deadline) throws Exception {
        try (Read overlap = start(source, 4096, 4096, false, deadline, 2);
             Read ending = start(source, tail, tailCount, true, deadline, 2)) {
            return new byte[][]{overlap.get(deadline), ending.get(deadline)};
        }
    }

    private static Read start(PrefixedIsoMedia.Source source, long offset, int count,
            boolean openEnded, long deadline, int attempts) throws Exception {
        if (deadline <= System.nanoTime()) throw new TimeoutException("Media probe deadline");
        Read pending = new Read();
        pending.future = READS.submit(() -> {
            if (System.nanoTime() >= deadline) throw new TimeoutException("Media probe deadline");
            for (int attempt = 0; ; attempt++) {
                try {
                    Object[] raw = source.open("bytes=" + offset + "-"
                            + (openEnded ? "" : Long.toString(offset + count - 1)));
                    if (!PrefixedIsoMedia.valid(raw)) throw responseFailure(raw);
                    try (InputStream input = (InputStream) raw[2]) {
                        pending.active.set(input);
                        if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                        checkRange(raw, offset, -1, -1);
                        return PrefixedIsoMedia.take(input, count);
                    } finally { pending.active.set(null); }
                } catch (IOException failure) {
                    if (failure instanceof ResponseFailure && !((ResponseFailure)failure).retryable
                            || MediaFailureState.terminalReason(MediaFailureState.transport(failure)) != null
                            || attempt + 1 >= attempts || Thread.currentThread().isInterrupted()
                            || System.nanoTime() >= deadline) throw failure;
                }
            }
        });
        return pending;
    }

    private static final class Read implements AutoCloseable {
        final AtomicReference<InputStream> active = new AtomicReference<>();
        Future<byte[]> future;
        byte[] get(long deadline) throws Exception {
            return future.get(Math.max(1, deadline - System.nanoTime()), TimeUnit.NANOSECONDS);
        }
        @Override public void close() {
            if (future != null && !future.isDone()) { future.cancel(true); READS.purge(); MediaProbeBudget.close(active.get()); }
        }
    }

    /** Inspect only bytes already available on a plain-text media GET. Preserve the original stream. */
    static boolean reportsEmptyPlaybackAddress(Object[] raw) throws IOException {
        if (!PrefixedIsoMedia.valid(raw) || !Integer.valueOf(200).equals(raw[0])
                || !((String) raw[1]).split(";", 2)[0].trim().equalsIgnoreCase("text/plain")) return false;
        InputStream body = (InputStream) raw[2];
        int available = body.available();
        if (available < 1 || available > 96) return false;
        byte[] prefix = PrefixedIsoMedia.take(body, available);
        raw[2] = new SequenceInputStream(new ByteArrayInputStream(prefix), body);
        String message = new String(prefix, java.nio.charset.StandardCharsets.UTF_8).trim();
        return message.equals("播放链接为空") || message.equals("播放地址为空")
                || message.equalsIgnoreCase("empty playback URL");
    }

    static boolean nonMedia(Object[] raw) {
        if (!PrefixedIsoMedia.valid(raw)) return false;
        String mime = ((String) raw[1]).toLowerCase(java.util.Locale.ROOT).split(";", 2)[0].trim();
        return mime.equals("text/plain") || mime.equals("text/html")
                || mime.equals("application/json") || mime.equals("application/problem+json");
    }

    // Headerless responses can be verified by overlap and EOF. When a header
    // is supplied it must agree with every known coordinate of the request.
    private static void checkRange(Object[] raw, long start, long end, long length) throws ResponseFailure {
        if (!PrefixedIsoMedia.valid(raw) || !Integer.valueOf(206).equals(raw[0])
                || !PrefixedIsoMedia.identityEncoding(raw) || nonMedia(raw)) throw responseFailure(raw);
        String header = PrefixedIsoMedia.header(raw, "Content-Range");
        if (header == null) return;
        long[] coordinates = VirtualMediaRange.contentRange(header);
        if (coordinates == null || coordinates[0] != start || end >= 0 && coordinates[1] != end
                || length >= 0 && coordinates[2] != length) throw responseFailure(raw);
    }

    static void validateReopen(Object[] raw, long start, long end, long length) throws ResponseFailure {
        try {
            checkRange(raw, start, end, length);
        } catch (ResponseFailure failure) {
            if (raw != null && raw.length > 2 && raw[2] instanceof InputStream) close((InputStream)raw[2]);
            throw failure;
        }
    }

    static final class ResponseFailure extends IOException {
        final int status;
        final String reason;
        final boolean retryable;
        ResponseFailure(int status, String reason, boolean retryable) {
            super("Response code: " + status);
            this.status=status; this.reason=reason; this.retryable=retryable;
        }

        /** The bridge must not turn a rejected successful HTTP response into a
         * retryable gateway failure. Only fixed protocol reasons cross the host
         * boundary; upstream text is never a retry instruction. */
        String terminalReason() {
            if (retryable || status >= 400 && status <= 599) return null;
            switch (reason) {
                case "non_media_response":
                case "empty_playback_address":
                case "invalid_range_response": return reason;
                default: return "invalid_range_response";
            }
        }
    }

    static ResponseFailure responseFailure(Object[] raw) {
        int status=PrefixedIsoMedia.valid(raw) ? (Integer)raw[0] : 0;
        boolean text=nonMedia(raw);
        // A successful HTTP status with a non-media body may hide a failed
        // provider action. Its text is neither a transient-error signal nor
        // proof that repeating the provider callback is safe.
        return new ResponseFailure(status, text ? "non_media_response" : "invalid_range_response",
                status==408 || status==429 || status>=500);
    }

    /** Bound a verified range reopen as well as proof reads. An interrupted
     * late provider return must release its stream even after the caller left. */
    static Object[] open(PrefixedIsoMedia.Source source, String range, long deadline) throws Exception {
        AtomicReference<InputStream> active=new AtomicReference<>();
        return await(() -> {
            Object[] raw=source.open(range);
            if (PrefixedIsoMedia.valid(raw)) active.set((InputStream)raw[2]);
            if (Thread.currentThread().isInterrupted()) {
                close(active.get()); throw new InterruptedException();
            }
            return raw;
        }, active, deadline);
    }

    private static <T> T await(Callable<T> operation, AtomicReference<InputStream> active,
            long deadline) throws Exception {
        long remaining = deadline - System.nanoTime();
        if (remaining <= 0) { close(active.get()); throw new TimeoutException("Media probe deadline"); }
        Future<T> future;
        try { future = READS.submit(() -> {
            if (System.nanoTime() >= deadline) throw new TimeoutException("Media probe deadline");
            return operation.call();
        }); }
        catch (RejectedExecutionException busy) { close(active.get()); throw new IOException("Media probe capacity exhausted", busy); }
        try { return future.get(Math.max(1, deadline - System.nanoTime()), TimeUnit.NANOSECONDS); }
        finally {
            if (!future.isDone()) { future.cancel(true); READS.purge(); close(active.get()); }
        }
    }

    private static void close(InputStream input) {
        if (input != null) try { input.close(); } catch (IOException ignored) { }
    }
}
