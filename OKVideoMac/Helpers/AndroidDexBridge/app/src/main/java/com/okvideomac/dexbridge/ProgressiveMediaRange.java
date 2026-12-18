package com.okvideomac.dexbridge;

import java.io.*;
import java.util.*;
import java.util.concurrent.*;

/** Verified MP4 byte reuse outside libmpv. Publish small reads immediately,
 * while a bounded window amortizes distant audio/video reopen operations.
 * The reference ISO reader uses this progressive-window pattern; Media3's
 * MP4 extractor instead reduces reopens through sample selection. This host
 * adapter does not replace either extractor or claim to be upstream code. */
final class ProgressiveMediaRange implements AutoCloseable {
    static final int WINDOW = 4 * 1024 * 1024, CHUNK = 64 * 1024;
    private static final ThreadPoolExecutor WORKERS = new ThreadPoolExecutor(3, 3, 30,
            TimeUnit.SECONDS, new ArrayBlockingQueue<>(16), task -> daemon(task, "media-range"));
    private static final ScheduledExecutorService IDLE = Executors.newSingleThreadScheduledExecutor(
            task -> daemon(task, "media-range-idle"));
    // A provider response may own large internal read-ahead buffers. Bound
    // active and idle responses together, not only our own byte cache.
    private static final Semaphore OPEN_RESPONSES = new Semaphore(2);
    private static final ConcurrentLinkedQueue<Continuation> IDLE_RESPONSES = new ConcurrentLinkedQueue<>();
    static { WORKERS.allowCoreThreadTimeOut(true); }
    private static Thread daemon(Runnable task, String name) {
        Thread thread = new Thread(task, name); thread.setDaemon(true); return thread;
    }
    private final Object owner;
    private final java.util.function.Consumer<String> diagnostic;
    private final long length;
    private final Map<Long, Job> jobs = new HashMap<>();
    private final LinkedHashMap<Long, Continuation> continuations = new LinkedHashMap<>();
    private int readers;
    private boolean closed;
    private ScheduledFuture<?> idle;

    ProgressiveMediaRange(Object owner, long length) { this(owner, length, ignored -> {}); }
    ProgressiveMediaRange(Object owner, long length, java.util.function.Consumer<String> diagnostic) {
        this.owner = owner; this.length = length; this.diagnostic = diagnostic;
    }

    private static final class Continuation {
        final ProgressiveMediaRange owner;
        final long position;
        final InputStream input;
        ScheduledFuture<?> expiry;
        Continuation(ProgressiveMediaRange owner, long position, InputStream input) {
            this.owner = owner; this.position = position; this.input = input;
        }
    }

    private InputStream continuation(long position, long deadline) throws Exception {
        synchronized (this) {
            for (;;) {
                if (closed) throw new InterruptedIOException("Media context closed");
                Continuation existing = continuations.remove(position);
                if (existing != null) {
                    existing.expiry.cancel(false); IDLE_RESPONSES.remove(existing);
                    return existing.input;
                }
                Job previous = position % WINDOW == 0 ? jobs.get(position - WINDOW) : null;
                if (previous == null || !previous.readyToContinue || previous.cancelled) return null;
                long remaining = deadline - System.nanoTime();
                if (remaining <= 0) throw new IOException("Media continuation wait exceeded its time budget");
                TimeUnit.NANOSECONDS.timedWait(this, remaining);
            }
        }
    }

    /** Retain the unread part of an open-ended response at its exact next
     * coordinate. No speculative bytes are fetched and no worker stays busy.
     * A neighboring cache window can continue it without another provider call. */
    private boolean retain(long position, InputStream input, List<InputStream> discarded) {
        if (closed || position >= length) return false;
        Continuation old = continuations.remove(position);
        if (old != null) discarded.add(release(old));
        while (continuations.size() >= 2) {
            Long first = continuations.keySet().iterator().next();
            discarded.add(release(continuations.remove(first)));
        }
        Continuation saved = new Continuation(this, position, input);
        continuations.put(position, saved);
        saved.expiry = IDLE.schedule(() -> {
            synchronized (ProgressiveMediaRange.this) {
                if (!continuations.remove(position, saved)) return;
                IDLE_RESPONSES.remove(saved);
            }
            closeInput(saved.input);
        }, 12, TimeUnit.SECONDS);
        IDLE_RESPONSES.add(saved);
        return true;
    }

    /** Return the exact continuation, or reserve one slot for a fresh response.
     * A neighboring window can finish while this job waits for capacity. Check
     * it again before evicting idle streams; otherwise prefetch closes the very
     * response it was waiting to continue. */
    private InputStream acquireResponse(long position, long deadline) throws Exception {
        for (;;) {
            InputStream reused = continuation(position, deadline);
            if (reused != null) return reused;
            if (OPEN_RESPONSES.tryAcquire()) return null;
            Continuation idle = IDLE_RESPONSES.poll();
            if (idle != null) {
                if (idle.owner == this && idle.position == position) {
                    synchronized (this) {
                        if (continuations.remove(position, idle)) {
                            idle.expiry.cancel(false);
                            return idle.input;
                        }
                    }
                    continue;
                }
                InputStream discarded = null;
                synchronized (idle.owner) {
                    if (idle.owner.continuations.remove(idle.position, idle)) discarded = release(idle);
                }
                closeInput(discarded);
                continue;
            }
            long remaining = deadline - System.nanoTime();
            if (remaining <= 0) throw new IOException("Media response capacity wait exceeded its time budget");
            TimeUnit.NANOSECONDS.sleep(Math.min(remaining, TimeUnit.MILLISECONDS.toNanos(10)));
        }
    }

    // acquireResponse reserved the permit before this operation starts.
    private static Object[] openResponse(PrefixedIsoMedia.Source source, long position, long deadline) throws Exception {
        boolean transferred = false;
        try {
            Object[] raw = MediaProbeBudget.open(source, "bytes=" + position + "-", deadline);
            if (!PrefixedIsoMedia.valid(raw)) throw new IOException("Invalid media range response");
            Object[] result = raw.clone();
            result[2] = new FilterInputStream((InputStream)raw[2]) {
                private final java.util.concurrent.atomic.AtomicBoolean released = new java.util.concurrent.atomic.AtomicBoolean();
                @Override public void close() throws IOException {
                    if (!released.compareAndSet(false, true)) return;
                    try { super.close(); } finally { OPEN_RESPONSES.release(); }
                }
            };
            transferred = true;
            return result;
        } finally { if (!transferred) OPEN_RESPONSES.release(); }
    }

    private static void closeInput(InputStream input) {
        if (input != null) try { input.close(); } catch (IOException | RuntimeException ignored) { }
    }
    private static InputStream release(Continuation saved) {
        saved.expiry.cancel(false); IDLE_RESPONSES.remove(saved); return saved.input;
    }

    InputStream open(long start, long end, PrefixedIsoMedia.Source source) throws IOException {
        synchronized (this) {
            if (closed) throw new IOException("Media context closed");
            readers++;
            if (idle != null) { idle.cancel(false); idle = null; }
        }
        return new InputStream() {
            long position = start;
            byte[] chunk;
            int cursor;
            boolean finished;
            @Override public int read() throws IOException {
                byte[] one = new byte[1]; return read(one, 0, 1) < 0 ? -1 : one[0] & 255;
            }
            @Override public int read(byte[] b, int off, int count) throws IOException {
                if (count == 0) return 0;
                synchronized (ProgressiveMediaRange.this) {
                    long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12);
                    for (;;) {
                        if (finished || closed) throw new IOException("Media range closed");
                        if (position > end) return -1;
                        if (chunk == null || cursor == chunk.length) {
                            chunk = MediaRangeCache.prefix(owner, position, end); cursor = 0;
                        }
                        if (chunk != null) {
                            int n = Math.min(count, chunk.length - cursor);
                            System.arraycopy(chunk, cursor, b, off, n);
                            position += n; cursor += n;
                            return n;
                        }
                        long key = position / WINDOW * WINDOW;
                        Job job = jobs.get(key);
                        if (job != null && job.block != null && position >= job.blockStart
                                && position < job.blockStart + job.used) {
                            int from = (int)(position - job.blockStart);
                            int to = (int)Math.min(job.used, end - job.blockStart + 1);
                            chunk = Arrays.copyOfRange(job.block, from, to); cursor = 0;
                            continue;
                        }
                        if (job != null && job.failure != null) {
                            jobs.remove(key, job); throw job.failure;
                        }
                        if (job == null) {
                            // Resume at the missing chunk, not at the window's
                            // beginning, so a seek never downloads a large prefix.
                            job = new Job(key, position / CHUNK * CHUNK, source);
                            jobs.put(key, job);
                            try { job.future = WORKERS.submit(job); }
                            catch (RejectedExecutionException busy) {
                                jobs.remove(key, job); throw new IOException("Media range capacity exhausted", busy);
                            }
                        }
                        long remaining = deadline - System.nanoTime();
                        if (remaining <= 0) throw new IOException("Media range wait exceeded its time budget");
                        try { TimeUnit.NANOSECONDS.timedWait(ProgressiveMediaRange.this, remaining); }
                        catch (InterruptedException cancelled) {
                            Thread.currentThread().interrupt(); throw new InterruptedIOException("Media range interrupted");
                        }
                    }
                }
            }
            @Override public void close() {
                synchronized (ProgressiveMediaRange.this) {
                    if (finished) return;
                    finished = true; chunk = null; readers--;
                    ProgressiveMediaRange.this.notifyAll();
                    if (readers == 0 && !closed) idle = IDLE.schedule(() -> {
                        List<InputStream> discarded;
                        synchronized (ProgressiveMediaRange.this) {
                            discarded = readers == 0 ? cancelJobs() : Collections.emptyList();
                        }
                        discarded.forEach(ProgressiveMediaRange::closeInput);
                    }, 250, TimeUnit.MILLISECONDS);
                }
            }
        };
    }

    private final class Job implements Runnable {
        final long key, start;
        final PrefixedIsoMedia.Source source;
        final long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12);
        Future<?> future;
        boolean cancelled;
        boolean readyToContinue;
        IOException failure;
        byte[] block;
        int used;
        long blockStart;
        Job(long key, long start, PrefixedIsoMedia.Source source) {
            this.key = key; this.start = start; this.source = source;
        }
        @Override public void run() {
            InputStream input = null;
            long started = System.nanoTime();
            final long[] received = {0};
            long end = Math.min(length, key + WINDOW);
            boolean completed = false;
            boolean reused = false;
            try {
                long position = start;
                while (position < end) {
                    byte[] cached = MediaRangeCache.prefix(owner, position, end - 1);
                    if (cached == null) break;
                    position += cached.length;
                }
                if (position < end) {
                    boolean mayReopenEndedContinuation = false;
                    for (;;) {
                        for (int attempt = 0; input == null; attempt++) {
                            input = acquireResponse(position, deadline);
                            if (input != null) {
                                reused = true; mayReopenEndedContinuation = true;
                                break;
                            }
                            Object[] raw = openResponse(source, position, deadline);
                            if (!PrefixedIsoMedia.valid(raw)) throw MediaProbeBudget.responseFailure(raw);
                            input = (InputStream) raw[2];
                            try { SizedIsoMedia.validateRange(raw, position, length); break; }
                            catch (MediaProbeBudget.ResponseFailure rejected) {
                                if (attempt != 0 || !rejected.retryable || Thread.currentThread().isInterrupted()) throw rejected;
                                input = null;
                            }
                        }
                        synchronized (ProgressiveMediaRange.this) {
                            block = new byte[CHUNK]; used = 0; blockStart = position;
                        }
                        final long[] cursor = {position};
                        try {
                            MediaProbeBudget.transfer(input, end - position, (bytes, count) -> {
                                synchronized (ProgressiveMediaRange.this) {
                                    if (cancelled || closed) throw new InterruptedIOException("Media range canceled");
                                    for (int at = 0; at < count;) {
                                        int n = Math.min(CHUNK-used, count-at);
                                        boolean first = used == 0;
                                        System.arraycopy(bytes, at, block, used, n);
                                        used += n; cursor[0] += n; received[0] += n; at += n;
                                        // A short origin read must not allocate a new LRU
                                        // entry for every packet. Grow one stable chunk.
                                        if (first || used == CHUNK || cursor[0] == end) {
                                            MediaRangeCache.put(owner, blockStart, Arrays.copyOf(block, used));
                                        }
                                        // Readers can copy the in-flight prefix under this
                                        // lock. Small packets need neither a full block nor
                                        // a new cache allocation to become available.
                                        ProgressiveMediaRange.this.notifyAll();
                                        if (used == CHUNK) { used = 0; blockStart = cursor[0]; }
                                    }
                                    readyToContinue = cursor[0] == end;
                                }
                            });
                        } catch (EOFException ended) {
                            // Some relays finish an open-ended response at a chunk
                            // boundary. Reopen only when the retained response has
                            // supplied no byte at this coordinate. A fresh response
                            // or a partially read window ending early is an error.
                            if (!mayReopenEndedContinuation || received[0] != 0) throw ended;
                            closeInput(input); input = null;
                            mayReopenEndedContinuation = false;
                            continue;
                        }
                        completed = true;
                        break;
                    }
                }
            } catch (Exception error) {
                synchronized (ProgressiveMediaRange.this) {
                    if (!cancelled && !closed) failure = error instanceof IOException
                            ? (IOException)error : new IOException("Media range read failed", error);
                }
                if (error instanceof InterruptedException) Thread.currentThread().interrupt();
            } finally {
                List<InputStream> discarded = new ArrayList<>();
                synchronized (ProgressiveMediaRange.this) {
                    if (completed && !cancelled && retain(end, input, discarded)) input = null;
                    if (failure == null) jobs.remove(key, this);
                    readyToContinue = false;
                    ProgressiveMediaRange.this.notifyAll();
                }
                closeInput(input);
                discarded.forEach(ProgressiveMediaRange::closeInput);
                diagnostic.accept("stage=body_window bytes=" + received[0] + " elapsedMs="
                        + (System.nanoTime()-started)/1_000_000 + " cancelled=" + cancelled
                        + " reused=" + reused
                        + (failure == null ? "" : " reason=" + BridgeProxyFailure.diagnostic(failure)));
            }
        }
    }

    private List<InputStream> cancelJobs() {
        List<InputStream> discarded = new ArrayList<>();
        for (Job job : jobs.values()) {
            job.cancelled = true;
            if (job.future != null) job.future.cancel(true);
        }
        for (Continuation saved : continuations.values()) discarded.add(release(saved));
        continuations.clear();
        jobs.clear(); WORKERS.purge(); notifyAll();
        return discarded;
    }
    void clear() {
        List<InputStream> discarded;
        synchronized (this) { discarded = cancelJobs(); MediaRangeCache.clear(owner); }
        discarded.forEach(ProgressiveMediaRange::closeInput);
    }

    @Override public void close() {
        List<InputStream> discarded;
        synchronized (this) {
            if (closed) return;
            closed = true;
            if (idle != null) idle.cancel(false);
            discarded = cancelJobs(); MediaRangeCache.clear(owner);
        }
        discarded.forEach(ProgressiveMediaRange::closeInput);
    }
}
