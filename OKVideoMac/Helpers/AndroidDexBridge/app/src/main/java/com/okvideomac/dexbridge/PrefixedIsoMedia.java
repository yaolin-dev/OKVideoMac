package com.okvideomac.dexbridge;

import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;

/** A session-local representation proved from bytes, never from provider names.
 * Some file relays retain an image signature before a complete ISO BMFF file
 * and omit response ranges. Validate container offsets, actual Range behavior
 * and EOF before exposing the unprefixed, seekable representation. */
final class PrefixedIsoMedia {
    interface Source { Object[] open(String range) throws Exception; }
    private static final byte[] PNG = {(byte)137,80,78,71,13,10,26,10};
    private static final int HEAD = 8192, MAX_MOOV = 8 * 1024 * 1024, MAX_TRAILER = 65536;
    private static final long MAX_FILE = 16L * 1024 * 1024 * 1024 * 1024;
    final long prefix, length;
    private PrefixedIsoMedia(long prefix, long length) { this.prefix = prefix; this.length = length; }

    /** Restore every sniffed byte in raw, including when proof is rejected.
     * Normal media incurs no extra upstream request and retains all metadata. */
    static PrefixedIsoMedia inspect(Object[] raw, Source source) throws IOException {
        return inspect(raw, source, System.nanoTime());
    }
    static PrefixedIsoMedia inspect(Object[] raw, Source source, long started) throws IOException {
        if (!valid(raw) || ((Integer)raw[0] != 200 && (Integer)raw[0] != 206)) return null;
        String mime = ((String)raw[1]).toLowerCase(Locale.ROOT).split(";", 2)[0].trim();
        if (!Arrays.asList("application/octet-stream", "application/oct-stream", "video/mp4").contains(mime)) return null;
        String encoding = header(raw, "Content-Encoding");
        if (encoding != null && !encoding.equalsIgnoreCase("identity")) return null;
        long deadline = started + TimeUnit.SECONDS.toNanos(12);
        byte[] sniff = MediaProbeBudget.preserve(raw, 64, MediaProbeBudget.headerDeadline(started));
        if (sniff.length < 48 || !Arrays.equals(PNG, Arrays.copyOf(sniff, 8))
                || !type(sniff, 12).equals("ftyp")) return null;
        long ftypSize = u32(sniff, 8);
        if (ftypSize < 16 || ftypSize > 4096 || (ftypSize & 3) != 0) return null;
        byte[] head = MediaProbeBudget.preserve(raw, HEAD, MediaProbeBudget.headerDeadline(started));
        try {
            return prove(head, source, deadline);
        } catch (Exception rejected) {
            // An incomplete proof must not invent a length or alter any byte.
            if (rejected instanceof InterruptedException) Thread.currentThread().interrupt();
            return null;
        }
    }

    private static PrefixedIsoMedia prove(byte[] head, Source source, long deadline) throws Exception {
        if (head.length != HEAD) return null;
        byte[] overlap = read(source, 4096, 4096, false, deadline);
        if (!Arrays.equals(overlap, Arrays.copyOfRange(head, 4096, HEAD))
                || Arrays.equals(overlap, Arrays.copyOf(head, 4096))) return null;
        long offset = 8, minimumChunk = Long.MAX_VALUE;
        boolean movie = false;
        for (int boxes = 0; boxes < 16; boxes++) {
            byte[] h = offset + 16 <= HEAD ? Arrays.copyOfRange(head, (int)offset, (int)offset + 16)
                    : read(source, offset, 16, false, deadline);
            if (h.length < 16) return null;
            long size = u32(h, 0); int headerSize = size == 1 ? 16 : 8;
            if (size == 1) size = u64(h, 8);
            if (size < headerSize || size > MAX_FILE || offset > MAX_FILE - size) return null;
            String kind = type(h, 4);
            if (boxes == 0 && !kind.equals("ftyp")) return null;
            if (kind.equals("moov")) {
                if (movie || size > MAX_MOOV) return null;
                byte[] moov = read(source, offset, (int)size, false, deadline);
                if (moov.length != size) return null;
                minimumChunk = minimumChunk(moov, headerSize, moov.length, 0);
                movie = true;
            } else if (kind.equals("mdat")) {
                // Prove the image signature is outside the file's coordinates.
                // A file whose chunk table already includes it needs a different
                // representation and must remain untouched here.
                if (!movie || size < 4096 || minimumChunk != offset + headerSize - 8) return null;
                long end = offset + size;
                byte[] tail = read(source, end - 4096, 4096 + MAX_TRAILER + 1, true, deadline);
                if (tail.length < 4096 || tail.length == 4096 + MAX_TRAILER + 1) return null;
                // Open-ended read reached EOF within the byte budget. Retain
                // any small trailer; do not infer EOF solely from an atom size.
                return new PrefixedIsoMedia(8, end + tail.length - 4096 - 8);
            } else if (!Arrays.asList("ftyp", "free", "skip", "wide", "uuid").contains(kind)) return null;
            offset += size;
        }
        return null;
    }

    private static long minimumChunk(byte[] b, int start, int end, int depth) throws IOException {
        if (depth > 8) throw new IOException("Container nesting limit");
        long minimum = Long.MAX_VALUE;
        int at = start;
        while (at < end) {
            if (end - at < 8) throw new IOException("Incomplete container");
            long size = u32(b, at); int headerSize = size == 1 ? 16 : 8;
            if (headerSize == 16) { if (end - at < 16) throw new IOException("Incomplete container"); size = u64(b, at + 8); }
            if (size < headerSize || size > end - at) throw new IOException("Invalid container size");
            String kind = type(b, at + 4); int payload = at + headerSize, next = at + (int)size;
            if (Arrays.asList("trak", "mdia", "minf", "stbl").contains(kind)) {
                minimum = Math.min(minimum, minimumChunk(b, payload, next, depth + 1));
            } else if (kind.equals("stco") || kind.equals("co64")) {
                int width = kind.equals("stco") ? 4 : 8;
                if (next - payload < 8) throw new IOException("Invalid chunk table");
                long count = u32(b, payload + 4);
                if (count == 0 || count > (next - payload - 8) / width) throw new IOException("Invalid chunk count");
                for (int i = 0; i < count; i++) {
                    long value = width == 4 ? u32(b, payload + 8 + i * width) : u64(b, payload + 8 + i * width);
                    minimum = Math.min(minimum, value);
                }
            }
            at = next;
        }
        return minimum;
    }

    Object[] open(String requested, Source source, boolean headersOnly) throws Exception {
        long[] range = requested == null ? new long[]{0, -1} : VirtualMediaRange.requestedRange(requested);
        if (range == null || range[0] >= length) return new Object[]{416, "text/plain",
                new ByteArrayInputStream(new byte[0]), Collections.singletonMap("Content-Range", "bytes */" + length)};
        long start = range[0], end = range[1] < 0 ? length - 1 : Math.min(range[1], length - 1);
        Map<String,String> headers = new LinkedHashMap<>();
        headers.put("Content-Range", "bytes " + start + "-" + end + "/" + length);
        headers.put("Accept-Ranges", "bytes");
        if (headersOnly) return new Object[]{requested == null ? 200 : 206, "video/mp4", new ByteArrayInputStream(new byte[0]), headers};
        Object[] raw = source.open("bytes=" + (start + prefix) + "-" + (end + prefix));
        MediaProbeBudget.validateReopen(raw, start + prefix, end + prefix, length + prefix);
        // No credential or provider request header becomes a response header.
        return new Object[]{requested == null ? 200 : 206, "video/mp4", raw[2], headers};
    }

    static byte[] read(Source source, long start, int count, boolean openEnded, long deadline) throws Exception {
        return MediaProbeBudget.read(source, start, count, openEnded, deadline);
    }

    static boolean valid(Object[] r) { return r != null && r.length >= 3 && r[0] instanceof Integer && r[1] instanceof String && r[2] instanceof InputStream; }
    static boolean identityEncoding(Object[] r) { String e = header(r, "Content-Encoding"); return e == null || e.equalsIgnoreCase("identity"); }
    static String header(Object[] r, String name) {
        if (r.length > 3 && r[3] instanceof Map) for (Map.Entry<?,?> e : ((Map<?,?>)r[3]).entrySet())
            if (name.equalsIgnoreCase(String.valueOf(e.getKey()))) return String.valueOf(e.getValue());
        return null;
    }
    static byte[] take(InputStream input, int count) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream(Math.min(count, 8192));
        byte[] buffer = new byte[Math.min(count, 8192)];
        while (out.size() < count) { int n = input.read(buffer, 0, Math.min(buffer.length, count - out.size())); if (n < 0) break; if (n > 0) out.write(buffer, 0, n); }
        return out.toByteArray();
    }
    private static long u32(byte[] b, int i) { return ((b[i]&255L)<<24)|((b[i+1]&255L)<<16)|((b[i+2]&255L)<<8)|(b[i+3]&255L); }
    private static long u64(byte[] b, int i) throws IOException { long hi = u32(b,i), lo=u32(b,i+4); if (hi > 0x7fffffffL) throw new IOException("Container integer overflow"); return (hi<<32)|lo; }
    private static String type(byte[] b, int i) { return new String(b, i, 4, java.nio.charset.StandardCharsets.US_ASCII); }
}
