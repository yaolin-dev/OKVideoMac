package com.okvideomac.dexbridge;

import com.fongmi.chaquo.SourceLoader;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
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

/** Bounded, cancellable, configuration-owned transport for Python source bytes. */
final class BridgePythonSources implements SourceLoader {
    private static final int MAX_SOURCE_BYTES = 5 * 1024 * 1024, MAX_TOTAL_BYTES = 20 * 1024 * 1024;
    private final BridgePythonDescriptor descriptor;
    private final OkHttpClient client;
    private final Map<String, CompletableFuture<byte[]>> sources = new HashMap<>();
    private final Set<Call> calls = new HashSet<>();
    private boolean closed;
    private int totalBytes;

    BridgePythonSources(BridgePythonDescriptor descriptor, OkHttpClient client, BridgeSiteCookies cookies) {
        this.descriptor = descriptor;
        this.client = client.newBuilder().callTimeout(15, TimeUnit.SECONDS)
                .connectTimeout(10, TimeUnit.SECONDS).readTimeout(10, TimeUnit.SECONDS)
                .addNetworkInterceptor(chain -> {
                    Request request = chain.request();
                    String cookie = cookies.getCookie(request.url().toString());
                    Request.Builder builder = request.newBuilder().removeHeader("Cookie");
                    if (!cookie.isEmpty()) builder.header("Cookie", cookie);
                    Response response = chain.proceed(builder.build());
                    for (String value : response.headers("Set-Cookie")) cookies.setCookie(response.request().url().toString(), value);
                    return response;
                }).build();
    }

    @Override public byte[] read(String url) throws Exception {
        BridgePythonDescriptor.httpURL(url);
        CompletableFuture<byte[]> future;
        boolean leader;
        synchronized (this) {
            ensureOpen();
            leader = !sources.containsKey(url);
            if (leader && sources.size() >= 128) throw new IllegalStateException("Python source count exceeds 128");
            future = sources.computeIfAbsent(url, ignored -> new CompletableFuture<>());
        }
        if (leader) {
            try { future.complete(download(url)); }
            catch (Exception error) {
                // Avoid copying credential-bearing URLs or HTTP bodies into errors.
                future.completeExceptionally(error instanceof SourceFailure ? error : new SourceFailure("Python source download failed"));
            }
        }
        try { return future.get(); }
        catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new SourceFailure("Python source load cancelled"); }
        catch (ExecutionException error) { throw new SourceFailure(error.getCause().getMessage()); }
    }

    private byte[] download(String url) throws Exception {
        Call call = client.newCall(new Request.Builder().url(url).build());
        synchronized (this) { ensureOpen(); calls.add(call); }
        try (Response response = call.execute()) {
            if (response.code() == 404 && !url.equals(descriptor.rootURL)) return null;
            if (!response.isSuccessful() || response.body() == null) throw new SourceFailure("Python source HTTP " + response.code());
            if (response.body().contentLength() > MAX_SOURCE_BYTES) throw new SourceFailure("Python source exceeds 5 MiB");
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            try (InputStream input = response.body().byteStream()) {
                byte[] buffer = new byte[16384]; int count;
                while ((count = input.read(buffer)) != -1) {
                    if (Thread.currentThread().isInterrupted()) throw new SourceFailure("Python source load cancelled");
                    if (bytes.size() + count > MAX_SOURCE_BYTES) throw new SourceFailure("Python source exceeds 5 MiB");
                    bytes.write(buffer, 0, count);
                }
            }
            byte[] data = bytes.toByteArray();
            if (url.equals(descriptor.rootURL) && !BridgeJavaScriptDescriptor.sha256(data).equals(descriptor.sha256)) {
                throw new SourceFailure("Python source changed after inspection; reload the source");
            }
            synchronized (this) {
                ensureOpen();
                if (totalBytes + data.length > MAX_TOTAL_BYTES) throw new SourceFailure("Python sources exceed 20 MiB");
                totalBytes += data.length;
            }
            return data;
        } finally { synchronized (this) { calls.remove(call); } }
    }

    private void ensureOpen() { if (closed) throw new IllegalStateException("Python source owner closed"); }
    private static final class SourceFailure extends IllegalStateException {
        SourceFailure(String message) { super(message); }
    }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        calls.forEach(Call::cancel);
        calls.clear();
        sources.values().forEach(future -> future.cancel(false));
        sources.clear();
    }
}
