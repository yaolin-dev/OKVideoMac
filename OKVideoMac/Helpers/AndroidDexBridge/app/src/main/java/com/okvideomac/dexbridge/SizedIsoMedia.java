package com.okvideomac.dexbridge;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/** Finite, ordinary ISO BMFF files behind incomplete provider relays.
 * Proves nonzero coordinates and actual EOF, never infers EOF from atom sizes.
 * Bytes are unchanged. The tail index is retained so libmpv can reuse the proof
 * read instead of downloading the same index a second time. */
final class SizedIsoMedia {
    static final int HEAD = 8192, TAIL = 4096, MAX_INDEX = 16 * 1024 * 1024, MAX_TRAILER = 65536;
    private static final long MAX_FILE = 16L * 1024 * 1024 * 1024 * 1024;
    final long length;
    private final ProgressiveMediaRange body;
    final long indexOffset;
    final int cachedBytes;
    private final long tailOffset;
    // Global byte cap complements the session cap: hundreds of playback
    // sessions must not retain hundreds of multi-megabyte indexes. Identity
    // keys are exact proof instances, never shared URLs or provider names.
    private static final int CACHE_LIMIT = 32 * 1024 * 1024;
    private static final LinkedHashMap<SizedIsoMedia, byte[]> CACHE = new LinkedHashMap<>(8, 0.75f, true);
    private static int cacheBytes;
    static synchronized int retainedBytes() { return cacheBytes; }
    synchronized byte[] cachedTail() { synchronized (SizedIsoMedia.class) { return CACHE.get(this); } }
    void releaseCache() {
        synchronized (SizedIsoMedia.class) { byte[] bytes=CACHE.remove(this); if(bytes!=null)cacheBytes-=bytes.length; }
        body.clear();
    }
    private void cache(byte[] bytes) {
        synchronized (SizedIsoMedia.class) {
            while(cacheBytes + bytes.length > CACHE_LIMIT && !CACHE.isEmpty()) {
                SizedIsoMedia oldest=CACHE.keySet().iterator().next(); cacheBytes-=CACHE.remove(oldest).length;
            }
            CACHE.put(this, bytes); cacheBytes+=bytes.length;
        }
    }

    private SizedIsoMedia(long length, long indexOffset, long tailOffset, byte[] tail, Consumer<String> diagnostic) {
        this.length = length; this.indexOffset = indexOffset;
        this.tailOffset = tailOffset; this.cachedBytes = tail.length; cache(tail);
        body = new ProgressiveMediaRange(this, length, diagnostic);
    }

    static SizedIsoMedia inspect(Object[] raw, PrefixedIsoMedia.Source source) throws IOException {
        return inspect(raw, source, System.nanoTime(), ignored -> {});
    }

    static SizedIsoMedia inspect(Object[] raw, PrefixedIsoMedia.Source source,
            long started, Consumer<String> diagnostic) throws IOException {
        return inspect(raw, source, started, diagnostic, ignored -> {});
    }

    static SizedIsoMedia inspect(Object[] raw, PrefixedIsoMedia.Source source, long started,
            Consumer<String> diagnostic, Consumer<PendingProof> deferred) throws IOException {
        return inspect(raw, source, started, diagnostic, deferred, false);
    }

    static SizedIsoMedia inspect(Object[] raw, PrefixedIsoMedia.Source source, long started,
            Consumer<String> diagnostic, Consumer<PendingProof> deferred, boolean allowSequential) throws IOException {
        if (!candidate(raw)) return null;
        long deadline = started + TimeUnit.SECONDS.toNanos(18);
        byte[] sniff = MediaProbeBudget.preserve(raw, 64, MediaProbeBudget.headerDeadline(started));
        if (sniff.length < 16 || !type(sniff, 4).equals("ftyp")) return null;
        long firstSize = size(sniff, 0);
        if (firstSize < 16 || firstSize > 4096) return null;
        byte[] head = MediaProbeBudget.preserve(raw, HEAD, MediaProbeBudget.headerDeadline(started));
        if (head.length != HEAD) return null;
        // A front index permits linear playback of this very response. Range
        // coordinates and EOF still need a separate proof on an actual seek.
        if (allowSequential && hasFrontIndex(head)) {
            deferred.accept(new PendingProof(head, true));
            return null;
        }
        try {
            return prove(head, source, deadline, false, diagnostic);
        } catch (Exception rejected) {
            if (canRetryProof(rejected)) deferred.accept(new PendingProof(head, false));
            diagnostic.accept("stage=proof_rejected reason=" + BridgeProxyFailure.diagnostic(rejected));
            return null;
        }
    }

    private static boolean hasFrontIndex(byte[] head) {
        int at = 0;
        for (int boxes = 0; boxes < 16 && at + 8 <= head.length; boxes++) {
            long length = size(head, at);
            int headerLength = u32(head, at) == 1 ? 16 : 8;
            if (length < headerLength) return false;
            String box = type(head, at + 4);
            if (box.equals("moov")) return length > headerLength && length <= MAX_INDEX;
            if (!Arrays.asList("ftyp", "free", "skip", "wide", "uuid").contains(box)
                    || length > head.length - at) return false;
            at += (int) length;
        }
        return false;
    }

    static boolean canRetryProof(Throwable failure) {
        while (failure instanceof java.util.concurrent.ExecutionException && failure.getCause() != null) {
            failure = failure.getCause();
        }
        if (failure instanceof InterruptedException) Thread.currentThread().interrupt();
        if (failure instanceof MediaProbeBudget.ResponseFailure) {
            return ((MediaProbeBudget.ResponseFailure) failure).retryable;
        }
        // The provider registry wraps plugin and reflection failures. Follow
        // typed causes just as an ordinary media read does, never its message.
        String kind = MediaFailureState.transport(failure);
        return "timeout".equals(kind) || "transport".equals(kind);
    }

    /** Only an explicit seek may retry this recognized ISO file. Saved bytes are session-owned. */
    static final class PendingProof {
        private final byte[] head;
        final boolean hasSequentialStart;
        PendingProof(byte[] head, boolean hasSequentialStart) {
            this.head = head;
            this.hasSequentialStart = hasSequentialStart;
        }
        SizedIsoMedia verify(PrefixedIsoMedia.Source source, Consumer<String> diagnostic) throws Exception {
            return prove(head, source, System.nanoTime() + TimeUnit.SECONDS.toNanos(25), true, diagnostic);
        }
    }

    private static boolean matchesOverlap(byte[] head, byte[] overlap) {
        return Arrays.equals(overlap, Arrays.copyOfRange(head, HEAD / 2, HEAD))
                && !Arrays.equals(overlap, Arrays.copyOf(head, HEAD / 2));
    }

    /** One retry shared by all byte reads in an explicit seek, for temporary failures only. */
    private static final class SeekProofReads {
        private boolean retryAvailable = true;
        byte[] read(PrefixedIsoMedia.Source source, long offset, int count, boolean openEnded, long deadline) throws Exception {
            try {
                return MediaProbeBudget.readOnce(source, offset, count, openEnded, deadline);
            } catch (Exception error) {
                if (!retryAvailable || !canRetryProof(error) || System.nanoTime() >= deadline) throw error;
                retryAvailable = false;
                return MediaProbeBudget.readOnce(source, offset, count, openEnded, deadline);
            }
        }
    }

    private static SizedIsoMedia prove(byte[] head, PrefixedIsoMedia.Source source, long deadline,
            boolean serial, Consumer<String> diagnostic) throws Exception {
        SeekProofReads seek = serial ? new SeekProofReads() : null;
        long offset = 0, index = -1;
        for (int boxes = 0; boxes < 16; boxes++) {
            byte[] header = offset + 16 <= head.length
                    ? Arrays.copyOfRange(head, (int) offset, (int) offset + 16)
                    : (serial ? seek.read(source, offset, 16, false, deadline)
                              : MediaProbeBudget.read(source, offset, 16, false, deadline));
            if (header.length < 16) return null;
            long size = size(header, 0);
            int headerSize = u32(header, 0) == 1 ? 16 : 8;
            if (size < headerSize || size > MAX_FILE - offset) return null;
            String kind = type(header, 4);
            if (kind.equals("moov")) {
                if (index >= 0 || size > MAX_INDEX) return null;
                index = offset;
            } else if (kind.equals("mdat")) {
                if (size < TAIL) return null;
                long end = offset + size, tailStart = end - TAIL;
                // A single open-ended request retrieves both the final
                // data overlap and a tail moov (when present), up to EOF.
                int limit = TAIL + (index < 0 ? MAX_INDEX : 0) + MAX_TRAILER + 1;
                byte[] overlap, bytes;
                if (serial) {
                    overlap = seek.read(source, HEAD / 2, HEAD / 2, false, deadline);
                    if (!matchesOverlap(head, overlap)) return null;
                    bytes = seek.read(source, tailStart, limit, true, deadline);
                } else {
                    byte[][] pair = MediaProbeBudget.pair(source, tailStart, limit, deadline);
                    overlap = pair[0];
                    bytes = pair[1];
                }
                if (!matchesOverlap(head, overlap)) return null;
                diagnostic.accept("stage=range_verified");
                if (bytes.length < TAIL || bytes.length == limit) return null;
                if (index < 0) {
                    int at = TAIL;
                    for (int trailingBoxes = 0; at + 8 <= bytes.length && trailingBoxes < 16; trailingBoxes++) {
                        String trailing = type(bytes, at + 4);
                        long trailingSize = size(bytes, at);
                        int trailingHeader = u32(bytes, at) == 1 ? 16 : 8;
                        if (trailingSize < trailingHeader || trailingSize > bytes.length - at) return null;
                        if (trailing.equals("moov")) {
                            if (index >= 0 || trailingSize > MAX_INDEX) return null;
                            index = tailStart + at;
                        } else if (!Arrays.asList("free", "skip", "wide", "uuid").contains(trailing)) return null;
                        at += (int) trailingSize;
                    }
                    if (index < 0 || at != bytes.length) return null;
                }
                if (serial) {
                    // Confirm the actual tail represents the same coordinates on a second bounded read.
                    int sampleStart = 512, sampleSize = 512;
                    byte[] sample = seek.read(source, tailStart + sampleStart, sampleSize, false, deadline);
                    if (!Arrays.equals(sample, Arrays.copyOfRange(bytes, sampleStart, sampleStart + sampleSize))) return null;
                }
                diagnostic.accept("stage=eof_verified cached_bytes=" + bytes.length);
                SizedIsoMedia result = new SizedIsoMedia(tailStart + bytes.length, index, tailStart, bytes, diagnostic);
                MediaRangeCache.put(result, 0, head);
                return result;
            } else if (!Arrays.asList("ftyp", "free", "skip", "wide", "uuid").contains(kind)) return null;
            offset += size;
        }
        return null;
    }

    private static boolean candidate(Object[] raw) {
        if (!PrefixedIsoMedia.valid(raw) || !Integer.valueOf(206).equals(raw[0])
                || PrefixedIsoMedia.header(raw, "Content-Range") != null
                || PrefixedIsoMedia.header(raw, "Accept-Ranges") != null
                || !PrefixedIsoMedia.identityEncoding(raw)) return false;
        String mime = ((String) raw[1]).toLowerCase(Locale.ROOT).split(";", 2)[0].trim();
        return Arrays.asList("application/octet-stream", "application/oct-stream", "video/mp4", "video/quicktime").contains(mime);
    }

    Object[] decorate(Object[] raw, String requested) throws IOException {
        long[] range = requested == null ? new long[]{0, -1} : VirtualMediaRange.requestedRange(requested);
        if (range == null || range[0] >= length) { close(raw); return unsatisfiable(); }
        validate(raw, range[0]);
        long end = range[1] < 0 ? length - 1 : Math.min(range[1], length - 1);
        return response(requested, range[0], end, MediaRangeCache.capture(this, range[0], bounded((InputStream) raw[2], end - range[0] + 1)));
    }

    Object[] open(String requested, PrefixedIsoMedia.Source source, boolean headersOnly) throws Exception {
        return open(requested, source, headersOnly, false);
    }

    Object[] open(String requested, PrefixedIsoMedia.Source source, boolean headersOnly, boolean continuous) throws Exception {
        long[] range = requested == null ? new long[]{0, -1} : VirtualMediaRange.requestedRange(requested);
        if (range == null || range[0] >= length) return unsatisfiable();
        long start = range[0], end = range[1] < 0 ? length - 1 : Math.min(range[1], length - 1);
        if (headersOnly) return response(requested, start, end, new ByteArrayInputStream(new byte[0]));
        byte[] tail = cachedTail();
        if (tail != null && start >= tailOffset) {
            return response(requested, start, end,
                    new ByteArrayInputStream(tail, (int) (start - tailOffset), (int) (end - start + 1)));
        }
        if (continuous) {
            // The native host already owns a bounded byte cache and two
            // continuous readers. Keep response ownership with this request;
            // nesting a second read-ahead queue adds waits after distant seeks.
            // The native reader owns retries for continuous reads.
            Object[] raw = source.open("bytes=" + start + "-");
            validate(raw, start);
            return response(requested, start, end, bounded((InputStream)raw[2], end-start+1));
        }
        // Open-ended reads avoid relays whose bounded end handling is broken.
        // The downstream body is still strictly limited to the requested range.
        PushbackInputStream stream = new PushbackInputStream(body.open(start,end,source), 1);
        try {
            int first = stream.read();
            if (first < 0) throw new EOFException("Media range truncated");
            stream.unread(first);
            return response(requested,start,end,bounded(stream,end-start+1));
        } catch (Exception failure) { stream.close(); throw failure; }
    }

    private void validate(Object[] raw, long start) throws IOException { validateRange(raw, start, length); }

    static void validateRange(Object[] raw, long start, long length) throws IOException {
        MediaProbeBudget.validateReopen(raw, start, -1, length);
    }

    private Object[] response(String requested, long start, long end, InputStream body) {
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("Content-Range", "bytes " + start + "-" + end + "/" + length);
        headers.put("Accept-Ranges", "bytes");
        return new Object[]{requested == null ? 200 : 206, "video/mp4", body, headers};
    }
    private Object[] unsatisfiable() {
        return new Object[]{416, "text/plain", new ByteArrayInputStream(new byte[0]),
                Collections.singletonMap("Content-Range", "bytes */" + length)};
    }
    static InputStream bounded(InputStream source, long length) {
        return new FilterInputStream(source) {
            long remaining = length;
            @Override public int read() throws IOException {
                byte[] b = new byte[1]; return read(b, 0, 1) < 0 ? -1 : b[0] & 255;
            }
            @Override public int read(byte[] b, int off, int len) throws IOException {
                if (len == 0) return 0;
                if (remaining == 0) return -1;
                int n = in.read(b, off, (int) Math.min(len, remaining));
                if (n < 0) throw new EOFException("Media range truncated");
                remaining -= n; return n;
            }
            @Override public long skip(long n) throws IOException {
                long skipped = in.skip(Math.min(Math.max(0, n), remaining)); remaining -= skipped; return skipped;
            }
            @Override public boolean markSupported() { return false; }
        };
    }
    private static void close(Object[] raw) {
        if (PrefixedIsoMedia.valid(raw)) try { ((InputStream) raw[2]).close(); } catch (IOException ignored) { }
    }
    private static long size(byte[] b, int at) {
        if (at < 0 || at + 8 > b.length) return -1;
        long n = u32(b, at);
        if (n != 1) return n;
        if (at + 16 > b.length || u32(b, at + 8) > 0x7fffffffL) return -1;
        return (u32(b, at + 8) << 32) | u32(b, at + 12);
    }
    private static long u32(byte[] b, int at) {
        return ((b[at] & 255L) << 24) | ((b[at + 1] & 255L) << 16)
                | ((b[at + 2] & 255L) << 8) | (b[at + 3] & 255L);
    }
    private static String type(byte[] b, int at) { return new String(b, at, 4, StandardCharsets.US_ASCII); }
}
