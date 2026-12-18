package com.okvideomac.dexbridge;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;

/** Bounded, local HTTP fixture. It cannot contact a provider or use an account. */
final class NetworkFixtureServer implements AutoCloseable {
    final ServerSocket server;
    final Thread worker;
    final BlockingQueue<Received> requests = new LinkedBlockingQueue<>();
    volatile Throwable failure;
    volatile Socket active;
    volatile boolean closed;

    NetworkFixtureServer(Function<Received, Reply> responder) throws IOException {
        server = new ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"));
        worker = new Thread(() -> {
            while (!closed) {
                try (Socket socket = server.accept()) {
                    active = socket;
                    socket.setSoTimeout(5000);
                    Received request = read(socket.getInputStream());
                    requests.add(request);
                    Reply reply = responder.apply(request);
                    StringBuilder head = new StringBuilder("HTTP/1.1 ").append(reply.code).append(" Fixture\r\n");
                    reply.headers.forEach((key, value) -> head.append(key).append(": ").append(value).append("\r\n"));
                    head.append("Content-Length: ").append(reply.body.length).append("\r\nConnection: close\r\n\r\n");
                    try {
                        socket.getOutputStream().write(head.toString().getBytes(StandardCharsets.UTF_8));
                        socket.getOutputStream().write(reply.body);
                    } catch (IOException error) {
                        if (!reply.allowClientDisconnect) throw error;
                    }
                } catch (Throwable error) {
                    if (!closed) failure = error;
                    return;
                } finally { active = null; }
            }
        }, "OKVideo local HTTP fixture");
        worker.setDaemon(true);
        worker.start();
    }

    String url(String path) { return "http://127.0.0.1:" + server.getLocalPort() + path; }
    int port() { return server.getLocalPort(); }

    Received take() throws Exception {
        Received result = requests.poll(5, TimeUnit.SECONDS);
        if (result == null) throw new AssertionError("Expected local fixture request", failure);
        return result;
    }

    private static Received read(InputStream input) throws IOException {
        String[] requestLine = line(input).split(" ", 3);
        if (requestLine.length != 3) throw new IOException("Invalid fixture request");
        Map<String, String> headers = new LinkedHashMap<>();
        for (int count = 0; count < 100; count++) {
            String line = line(input);
            if (line.isEmpty()) break;
            int separator = line.indexOf(':');
            if (separator < 0) throw new IOException("Invalid fixture header");
            headers.put(line.substring(0, separator).toLowerCase(Locale.ROOT), line.substring(separator + 1).trim());
        }
        int size = Integer.parseInt(headers.getOrDefault("content-length", "0"));
        if (size < 0 || size > 1024 * 1024) throw new IOException("Fixture body too large");
        byte[] bytes = new byte[size];
        int offset = 0;
        while (offset < size) {
            int count = input.read(bytes, offset, size - offset);
            if (count < 0) throw new IOException("Truncated fixture body");
            offset += count;
        }
        return new Received(requestLine[0], requestLine[1], headers, new String(bytes, StandardCharsets.UTF_8));
    }

    private static String line(InputStream input) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        while (bytes.size() < 16384) {
            int next = input.read();
            if (next < 0) throw new IOException("Truncated fixture headers");
            if (next == '\n') return bytes.toString(StandardCharsets.UTF_8.name()).replaceFirst("\r$", "");
            bytes.write(next);
        }
        throw new IOException("Fixture header too long");
    }

    @Override public void close() throws Exception {
        closed = true;
        server.close();
        Socket socket = active;
        if (socket != null) socket.close();
        worker.interrupt();
        worker.join(2000);
        if (worker.isAlive()) throw new AssertionError("Fixture worker did not stop");
        if (failure != null) throw new AssertionError("Local fixture failed", failure);
    }

    static final class Received {
        final String method, path, body;
        final Map<String, String> headers;
        Received(String method, String path, Map<String, String> headers, String body) {
            this.method = method; this.path = path; this.headers = headers; this.body = body;
        }
    }

    static final class Reply {
        final int code;
        final Map<String, String> headers;
        final byte[] body;
        final boolean allowClientDisconnect;
        Reply(int code, Map<String, String> headers, byte[] body) { this(code, headers, body, false); }
        Reply(int code, Map<String, String> headers, byte[] body, boolean allowClientDisconnect) {
            this.code = code; this.headers = headers; this.body = body; this.allowClientDisconnect = allowClientDisconnect;
        }
        static Reply text(String text) { return new Reply(200, Map.of(), text.getBytes(StandardCharsets.UTF_8)); }
        static Reply redirect(int code, String location) { return new Reply(code, Map.of("Location", location), new byte[0]); }
    }
}
