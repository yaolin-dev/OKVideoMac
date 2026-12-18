package com.okvideomac.dexbridge;

import fi.iki.elonen.NanoHTTPD;
import java.io.*;
import java.lang.reflect.Field;
import java.util.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicBoolean;

/** One owned stream for both FongMi proxy response forms. HTTP framing belongs
 * to the bridge, not to Response.send(), which swallows transport failures. */
final class ProxyResponse {
    private static final Field HEADERS = field("header");
    private static final Field LENGTH = field("contentLength");
    private static final Field CHUNKED = field("chunkedTransfer");

    static final class Framing {
        final long length;
        Framing(long length) { this.length = length; }
    }

    private static Field field(String name) {
        try {
            // NanoHTTPD 2.3.1 exposes its body/status but no header iterator or
            // length accessor. Pin and test these fields from the same ABI.
            Field field = NanoHTTPD.Response.class.getDeclaredField(name);
            field.setAccessible(true);
            return field;
        } catch (ReflectiveOperationException error) {
            throw new ExceptionInInitializerError(error);
        }
    }

    static Object[] normalize(Object[] raw) throws IOException {
        if (raw != null && raw.length > 4 && raw[4] instanceof Framing) return raw;
        NanoHTTPD.Response response = raw != null && raw.length > 0
                && raw[0] instanceof NanoHTTPD.Response ? (NanoHTTPD.Response) raw[0] : null;
        InputStream original = response != null ? response.getData()
                : raw != null && raw.length > 2 && raw[2] instanceof InputStream ? (InputStream) raw[2] : null;
        CloseOnce stream = new CloseOnce(original == null ? new ByteArrayInputStream(new byte[0]) : original);
        InputStream owned = stream;
        try {
            if (response != null) {
                // A custom Response.close() may perform additional cleanup.
                // Its super.close() and our fallback must close data only once.
                response.setData(stream);
                owned = new ResponseBody(stream, response);
            }
            int status;
            String mime;
            Object rawHeaders;
            long length = -1;
            if (response != null) {
                if (response.getStatus() == null) throw new IOException("Missing proxy status");
                status = response.getStatus().getRequestStatus();
                mime = response.getMimeType();
                rawHeaders = HEADERS.get(response);
                if (!CHUNKED.getBoolean(response)) length = LENGTH.getLong(response);
            } else {
                if (raw == null || raw.length < 3 || !(raw[0] instanceof Integer)
                        || !(raw[1] instanceof String) || original == null)
                    throw new IOException("Invalid proxy response shape");
                status = (Integer)raw[0]; mime = (String)raw[1];
                rawHeaders = raw.length > 3 ? raw[3] : null;
            }
            Map<String,String> headers = headers(rawHeaders);
            if (response != null && length >= 0) {
                String explicit = header(headers, "Content-Length");
                if (explicit != null) {
                    if (!explicit.matches("[0-9]+")) throw new IOException("Invalid proxy content length");
                    length = Long.parseLong(explicit);
                }
            }
            String contentType = header(headers, "Content-Type");
            if (contentType != null) mime = contentType;
            if (mime == null || mime.trim().isEmpty()) mime = "application/octet-stream";
            if (mime.indexOf('\r') >= 0 || mime.indexOf('\n') >= 0 || mime.indexOf('\0') >= 0)
                throw new IOException("Invalid proxy content type");
            if (status < 100 || status > 599) status = 502;
            if (status >= 400) headers.put("X-TV-Proxy-Error", "1");
            // Response's optional gzip generation is a delivery optimization.
            // Relay original data as-is; retain an explicit Content-Encoding
            // only when the provider supplied it for those original bytes.
            return new Object[]{status, mime, owned, headers, new Framing(length)};
        } catch (Exception error) {
            try { owned.close(); } catch (Exception close) { if (close != error) error.addSuppressed(close); }
            if (error instanceof IOException) throw (IOException)error;
            throw new IOException("Invalid proxy response metadata", error);
        }
    }

    private static Map<String,String> headers(Object raw) throws IOException {
        Map<String,String> result = new LinkedHashMap<>();
        if (raw == null) return result;
        if (!(raw instanceof Map)) throw new IOException("Invalid proxy headers");
        for (Map.Entry<?,?> item : ((Map<?,?>)raw).entrySet()) {
            if (!(item.getKey() instanceof String) || !(item.getValue() instanceof String))
                throw new IOException("Invalid proxy header entry");
            String name = (String)item.getKey(), value = (String)item.getValue();
            if (!name.matches("[!#$%&'*+.^_`|~0-9A-Za-z-]+")
                    || value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0 || value.indexOf('\0') >= 0)
                throw new IOException("Invalid proxy header characters");
            result.put(name, value);
        }
        return result;
    }
    private static String header(Map<String,String> headers, String name) {
        String found = null;
        for (Map.Entry<String,String> item : headers.entrySet())
            if (name.equalsIgnoreCase(item.getKey())) found = item.getValue();
        return found;
    }
    static long fixedLength(Object[] response) {
        return response.length > 4 && response[4] instanceof Framing ? ((Framing)response[4]).length : -1;
    }
    static boolean bodyless(int status) { return status < 200 || status == 204 || status == 304; }

    /** Reserved host metadata. The provider cannot advertise a deferred proof. */
    static Object[] withRangeProofState(Object[] raw, String state) throws IOException {
        if (state == null && PrefixedIsoMedia.header(raw, "X-OKVideoMac-Range-Proof") == null) return raw;
        Object[] result = normalize(raw);
        Map<String, String> values = headers(result[3]);
        values.keySet().removeIf(key -> "X-OKVideoMac-Range-Proof".equalsIgnoreCase(key));
        if (state != null) values.put("X-OKVideoMac-Range-Proof", state);
        result = result.clone();
        result[3] = values;
        return result;
    }

    static void relay(BufferedOutputStream output, Object[] raw, boolean head,
                      MediaRelay.Observer observer) throws IOException {
        Object[] response = normalize(raw);
        InputStream body = (InputStream)response[2];
        byte[] wireHeaders;
        long expected = fixedLength(response);
        int status = (Integer)response[0];
        boolean chunked;
        try {
            Map<?,?> headers = (Map<?,?>)response[3];
            Set<String> connectionHeaders = new HashSet<>();
            for (Map.Entry<?,?> entry : headers.entrySet()) {
                if ("Connection".equalsIgnoreCase((String)entry.getKey()))
                    for (String token : ((String)entry.getValue()).split(","))
                        connectionHeaders.add(token.trim().toLowerCase(Locale.ROOT));
                if ("Content-Range".equalsIgnoreCase((String)entry.getKey()) && (status == 200 || status == 206)) {
                    long[] range = VirtualMediaRange.contentRange((String)entry.getValue());
                    if (range != null) {
                        long count = range[1] - range[0] + 1;
                        if (expected >= 0 && expected != count)
                            throw new IOException("Proxy length disagrees with content range");
                        expected = count;
                    }
                }
            }
            // Content-Range can establish an exact body length even when the
            // provider used a legacy/chunked response. Choose wire framing
            // after that validation, so verified byte ranges expose their
            // length to the native HTTP reader as well as their coordinates.
            chunked = expected < 0 && !bodyless(status);
            StringBuilder text = new StringBuilder("HTTP/1.1 ").append(status).append(" Proxy Response\r\n")
                    .append("Content-Type: ").append(response[1]).append("\r\nConnection: close\r\n");
            if (!bodyless(status)) {
                if (chunked) text.append("Transfer-Encoding: chunked\r\n");
                else text.append("Content-Length: ").append(expected).append("\r\n");
            }
            for (Map.Entry<?,?> entry : headers.entrySet()) {
                String name = (String)entry.getKey(), lower = name.toLowerCase(Locale.ROOT);
                // Framing and hop-by-hop headers belong to this connection.
                if (Arrays.asList("content-type", "content-length", "transfer-encoding", "connection",
                        "keep-alive", "proxy-connection", "te", "trailer", "upgrade",
                        "x-okvideomac-media-failure").contains(lower)
                        || connectionHeaders.contains(lower)) continue;
                text.append(name).append(": ").append(entry.getValue()).append("\r\n");
            }
            wireHeaders = text.append("\r\n").toString().getBytes(StandardCharsets.ISO_8859_1);
        } catch (Exception error) {
            try { body.close(); } catch (Exception close) { if (close != error) error.addSuppressed(close); }
            if (error instanceof IOException) throw (IOException)error;
            throw new IOException("Invalid proxy framing", error);
        }
        MediaRelay.write(output, wireHeaders, body, expected, head || bodyless(status), observer, chunked);
    }

    private static class CloseOnce extends FilterInputStream {
        private final AtomicBoolean closed = new AtomicBoolean();
        CloseOnce(InputStream body) { super(body); }
        @Override public void close() throws IOException { if (closed.compareAndSet(false, true)) super.close(); }
    }
    private static final class ResponseBody extends FilterInputStream {
        private final NanoHTTPD.Response owner;
        private final AtomicBoolean closed = new AtomicBoolean();
        ResponseBody(InputStream body, NanoHTTPD.Response owner) { super(body); this.owner=owner; }
        @Override public void close() throws IOException {
            if (!closed.compareAndSet(false, true)) return;
            IOException failure = null;
            try { owner.close(); } catch (IOException error) { failure = error; }
            finally {
                try { in.close(); } catch (IOException error) {
                    if (failure == null) failure = error; else failure.addSuppressed(error);
                }
            }
            if (failure != null) throw failure;
        }
    }
}
