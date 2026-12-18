package com.okvideomac.dexbridge;

import com.fongmi.quickjs.utils.Module;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.charset.Charset;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import okhttp3.Call;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

/** Per-provider bounded module cache, including late dynamic imports. */
final class BridgeJavaScriptModule extends Module implements AutoCloseable {
    private static final class ModuleFailure extends IllegalStateException {
        ModuleFailure(String message) { super(message); }
    }
    private static final int MAX_SOURCE_BYTES = 5 * 1024 * 1024;
    private static final int MAX_TOTAL_BYTES = 20 * 1024 * 1024;
    private final BridgeJavaScriptDescriptor descriptor;
    private final OkHttpClient client;
    private final Map<String, CompletableFuture<String>> sources = new HashMap<>();
    private final Set<Call> calls = new HashSet<>();
    private boolean closed;
    private int totalBytes;

    BridgeJavaScriptModule(BridgeJavaScriptDescriptor descriptor, OkHttpClient client) {
        this.descriptor = descriptor;
        this.client = client.newBuilder().callTimeout(15, TimeUnit.SECONDS)
                .connectTimeout(10, TimeUnit.SECONDS).readTimeout(10, TimeUnit.SECONDS).build();
    }

    @Override public String load(String name) {
        if (name.startsWith("assets://")) {
            synchronized (this) { ensureOpen(); }
            return super.load(name);
        }
        BridgeJavaScriptDescriptor.httpURL(name);
        CompletableFuture<String> future;
        boolean leader;
        synchronized (this) {
            ensureOpen();
            leader = !sources.containsKey(name);
            if (leader && sources.size() >= 128) throw new IllegalStateException("JavaScript module count exceeds 128");
            future = sources.computeIfAbsent(name, ignored -> new CompletableFuture<>());
        }
        if (leader) {
            try { future.complete(download(name)); }
            catch (Exception error) {
                future.completeExceptionally(error instanceof ModuleFailure ? error
                        : new ModuleFailure("JavaScript module download or text decoding failed"));
            }
        }
        try { return future.get(); }
        catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new IllegalStateException("JavaScript module load cancelled", error); }
        catch (ExecutionException error) {
            // URLs may contain provider credentials. Keep failures bounded and
            // descriptive without copying a response body or source fragment.
            if (error.getCause() instanceof ModuleFailure failure) throw failure;
            throw new ModuleFailure("JavaScript module verification failed");
        }
    }

    private String download(String name) throws Exception {
        Call call = client.newCall(new Request.Builder().url(name).get().build());
        synchronized (this) { ensureOpen(); calls.add(call); }
        try (Response response = call.execute()) {
            if (!response.isSuccessful() || response.body() == null) {
                throw new ModuleFailure("JavaScript module HTTP " + response.code());
            }
            if (response.body().contentLength() > MAX_SOURCE_BYTES) throw new ModuleFailure("JavaScript module exceeds 5 MiB");
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            try (InputStream input = response.body().byteStream()) {
                byte[] buffer = new byte[16384];
                int count;
                while ((count = input.read(buffer)) != -1) {
                    if (bytes.size() + count > MAX_SOURCE_BYTES) throw new ModuleFailure("JavaScript module exceeds 5 MiB");
                    bytes.write(buffer, 0, count);
                }
            }
            Charset encoding = response.body().contentType() == null ? StandardCharsets.UTF_8
                    : response.body().contentType().charset(StandardCharsets.UTF_8);
            String source = encoding.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes.toByteArray())).toString();
            byte[] utf8 = source.getBytes(StandardCharsets.UTF_8);
            if (utf8.length > MAX_SOURCE_BYTES) throw new ModuleFailure("JavaScript module exceeds 5 MiB");
            String expected = descriptor.hashes.get(name);
            if (expected != null && !expected.equals(BridgeJavaScriptDescriptor.sha256(utf8))) {
                throw new ModuleFailure("JavaScript source changed after inspection; reload the source");
            }
            synchronized (this) {
                ensureOpen();
                if (totalBytes + utf8.length > MAX_TOTAL_BYTES) throw new ModuleFailure("JavaScript modules exceed 20 MiB");
                totalBytes += utf8.length;
            }
            return source;
        } finally { synchronized (this) { calls.remove(call); } }
    }

    private void ensureOpen() { if (closed) throw new IllegalStateException("JavaScript module owner closed"); }

    @Override public void close() {
        synchronized (this) {
            if (closed) return;
            closed = true;
            calls.forEach(Call::cancel);
            calls.clear();
            sources.values().forEach(future -> future.cancel(false));
            sources.clear();
        }
        super.clear();
    }
}
