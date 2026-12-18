package com.okvideomac.dexbridge;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.TimeUnit;

/** Session-local repair for finite Matroska files whose relay omits range
 * metadata. Container length alone is insufficient: prove nonzero byte reads
 * and exact EOF before advertising random access. Payload bytes never change. */
final class SizedMatroskaMedia {
    private static final int HEAD = 8192;
    private static final long MAX_FILE = 16L * 1024 * 1024 * 1024 * 1024;
    final long length;
    private SizedMatroskaMedia(long length) { this.length = length; }

    static SizedMatroskaMedia inspect(Object[] raw, PrefixedIsoMedia.Source source) throws IOException {
        return inspect(raw, source, ignored -> {});
    }
    static SizedMatroskaMedia inspect(Object[] raw, PrefixedIsoMedia.Source source, java.util.function.Consumer<String> diagnostic) throws IOException {
        return inspect(raw, source, System.nanoTime(), diagnostic);
    }
    static SizedMatroskaMedia inspect(Object[] raw, PrefixedIsoMedia.Source source, long started,
            java.util.function.Consumer<String> diagnostic) throws IOException {
        if (!PrefixedIsoMedia.valid(raw) || !Integer.valueOf(206).equals(raw[0])
                || PrefixedIsoMedia.header(raw, "Content-Range") != null
                || PrefixedIsoMedia.header(raw, "Accept-Ranges") != null
                || !PrefixedIsoMedia.identityEncoding(raw)) return null;
        String mime = ((String)raw[1]).toLowerCase(Locale.ROOT).split(";", 2)[0].trim();
        if (!Arrays.asList("application/octet-stream", "application/oct-stream", "video/x-matroska", "video/webm").contains(mime)) return null;
        long deadline = started + TimeUnit.SECONDS.toNanos(12);
        byte[] sniff = MediaProbeBudget.preserve(raw, 512, MediaProbeBudget.headerDeadline(started));
        long length = declaredLength(sniff);
        if (length < HEAD * 2L || length > MAX_FILE) return null;
        PrefixedIsoMedia.Source observed = range -> {
            Object[] value = source.open(range);
            diagnostic.accept("stage=probe_response status=" + (PrefixedIsoMedia.valid(value) ? value[0] : 0)
                    + " identity=" + PrefixedIsoMedia.identityEncoding(value == null ? new Object[0] : value));
            return value;
        };
        diagnostic.accept("stage=finite_header");
        byte[] head = MediaProbeBudget.preserve(raw, HEAD, MediaProbeBudget.headerDeadline(started));
        if (head.length != HEAD) { diagnostic.accept("stage=short_head"); return null; }
        try {
            byte[][] pair = MediaProbeBudget.pair(observed, length - 4096, deadline);
            byte[] overlap = pair[0];
            if (!Arrays.equals(overlap, Arrays.copyOfRange(head, HEAD / 2, HEAD))
                    || Arrays.equals(overlap, Arrays.copyOf(head, HEAD / 2))) { diagnostic.accept("stage=range_mismatch"); return null; }
            diagnostic.accept("stage=range_verified");
            byte[] tail = pair[1];
            if (tail.length != 4096) { diagnostic.accept("stage=eof_mismatch"); return null; }
            diagnostic.accept("stage=eof_verified");
            return new SizedMatroskaMedia(length);
        } catch (Exception rejected) {
            diagnostic.accept(rejected instanceof java.util.concurrent.TimeoutException ? "stage=proof_timeout" : "stage=range_read_failed");
            if (rejected instanceof InterruptedException) Thread.currentThread().interrupt();
            return null;
        }
    }

    /** EBML IDs retain their marker; sizes remove it. Unknown-sized segments,
     * overflow, unrelated document types and truncated headers are rejected. */
    static long declaredLength(byte[] b) {
        try {
            Element header = element(b, 0);
            if (header.id != 0x1a45dfa3L || header.size < 0 || header.end > b.length) return -1;
            boolean matroska = false;
            for (int at = header.body; at < header.end;) {
                Element child = element(b, at);
                if (child.size < 0 || child.end > header.end) return -1;
                if (child.id == 0x4282) {
                    String type = new String(b, child.body, (int)child.size, StandardCharsets.US_ASCII);
                    matroska = type.equals("matroska") || type.equals("webm");
                    if (!matroska) return -1;
                }
                at = (int)child.end;
            }
            if (!matroska) return -1;
            int at = (int)header.end;
            for (int count = 0; count < 8; count++) {
                Element e = element(b, at);
                if (e.size < 0) return -1;
                if (e.id == 0x18538067L) return e.end;
                if (e.id != 0xec || e.end >= b.length) return -1;
                at = (int)e.end;
            }
        } catch (IOException | IndexOutOfBoundsException rejected) { }
        return -1;
    }

    private static Element element(byte[] b, int at) throws IOException {
        long[] id = vint(b, at, true), size = vint(b, at + (int)id[1], false);
        int body = at + (int)id[1] + (int)size[1];
        if (size[0] > MAX_FILE - body) throw new IOException("EBML length exceeds limit");
        return new Element(id[0], size[0], body);
    }
    private static long[] vint(byte[] b, int at, boolean id) throws IOException {
        if (at < 0 || at >= b.length) throw new IOException("Truncated EBML integer");
        int width = 1, first = b[at] & 255;
        while (width <= 8 && (first & (1 << (8 - width))) == 0) width++;
        if (width > (id ? 4 : 8) || at + width > b.length) throw new IOException("Invalid EBML integer");
        long value = id ? first : first & ((1 << (8 - width)) - 1);
        for (int i = 1; i < width; i++) value = (value << 8) | (b[at + i] & 255);
        if (!id && value == (1L << (width * 7)) - 1) value = -1;
        return new long[]{value, width};
    }
    private static final class Element {
        final long id, size, end; final int body;
        Element(long id, long size, int body) { this.id=id; this.size=size; this.body=body; this.end=body+size; }
    }

    Object[] decorate(Object[] raw, String requested) throws IOException {
        long[] range = requested == null ? new long[]{0,-1} : VirtualMediaRange.requestedRange(requested);
        if (range == null || range[0] >= length) throw new MediaProbeBudget.ResponseFailure(416, "invalid_range_response", false);
        long start=range[0], end=range[1]<0 ? length-1 : Math.min(range[1],length-1);
        MediaProbeBudget.validateReopen(raw, start, end, length);
        InputStream body=(InputStream)raw[2];
        Map<String,String> headers=new LinkedHashMap<>();
        headers.put("Content-Range","bytes "+start+"-"+end+"/"+length);
        headers.put("Accept-Ranges","bytes");
        return new Object[]{requested==null?200:206,"video/x-matroska",body,headers};
    }

    Object[] open(String requested, PrefixedIsoMedia.Source source, boolean headersOnly) throws Exception {
        long[] range = requested == null ? new long[]{0,-1} : VirtualMediaRange.requestedRange(requested);
        if (range == null || range[0] >= length) return new Object[]{416,"text/plain",new ByteArrayInputStream(new byte[0]),Collections.singletonMap("Content-Range","bytes */"+length)};
        long end=range[1]<0 ? length-1 : Math.min(range[1],length-1);
        Object[] raw = headersOnly ? new Object[]{206,"video/x-matroska",new ByteArrayInputStream(new byte[0])}
                : source.open("bytes="+range[0]+"-"+end);
        return decorate(raw, requested);
    }
}
