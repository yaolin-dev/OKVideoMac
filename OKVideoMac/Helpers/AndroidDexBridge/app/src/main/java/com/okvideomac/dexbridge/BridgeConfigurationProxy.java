package com.okvideomac.dexbridge;

import android.content.Context;
import android.webkit.CookieManager;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** A cookie capability grants one visible configuration session its exact jar.
 * The normal loopback playback lease and Mac RPC listener remain unchanged. */
final class BridgeConfigurationProxy {
    static final String COOKIE = "OKVideoConfigSession";
    private static final ExecutorService CONNECTIONS = Executors.newFixedThreadPool(4);
    private static String interactionID = "";
    private static String token = "";
    private static ServerSocket guestListener;
    private static BridgeProviderOwnerRegistry.Binding owner;
    private static final java.util.Set<String> origins = new java.util.LinkedHashSet<>();

    static synchronized void prepare(Context context, String id, CookieManager cookies,
                                     java.util.function.Consumer<Boolean> ready) throws IOException {
        if (!BridgeInteractionRegistry.ownsLatest(id) || BridgeInteractionRegistry.terminal(id)) {
            throw new IOException("Configuration interaction expired");
        }
        BridgeProviderOwnerRegistry.Binding binding = BridgeProviderOwnerRegistry.binding(id);
        if (binding == null) throw new IOException("Configuration provider is unavailable");
        if (cookies == null) throw new IOException("An isolated browser cookie manager is required");
        if (!id.equals(interactionID) || !binding.sameOwner(owner)) initialize(context, id, binding);
        final String capability = token;
        final java.util.concurrent.atomic.AtomicInteger pending = new java.util.concurrent.atomic.AtomicInteger(origins.size());
        final java.util.concurrent.atomic.AtomicBoolean accepted = new java.util.concurrent.atomic.AtomicBoolean(true);
        // Completion is explicit: navigation must not race capability writes.
        for (String origin : origins) cookies.setCookie(origin + "/proxy",
                COOKIE + "=" + capability + "; Path=/proxy; HttpOnly; SameSite=Strict", ok -> {
                    if (!ok) accepted.set(false);
                    if (pending.decrementAndGet() == 0) {
                        synchronized (BridgeConfigurationProxy.class) {
                            ready.accept(accepted.get() && capability.equals(token) && id.equals(interactionID)
                                    && binding.sameOwner(owner) && BridgeInteractionRegistry.ownsLatest(id)
                                    && !BridgeInteractionRegistry.terminal(id));
                        }
                    }
                });
    }

    private static void initialize(Context context, String id, BridgeProviderOwnerRegistry.Binding binding) throws IOException {
        close();
        int port = FongMiCompatProxyServer.ensureStarted(context);
        String ip = com.github.catvod.utils.Util.getIp().trim();
        InetAddress address = ip.isEmpty() ? InetAddress.getLoopbackAddress() : InetAddress.getByName(ip);
        // Bind only the actual guest address; never expose the Mac RPC server
        // or change the existing loopback playback listener's address.
        ServerSocket server = null;
        if (!address.isLoopbackAddress() && !address.isAnyLocalAddress()) {
            server = new ServerSocket();
            server.setReuseAddress(true);
            server.bind(new InetSocketAddress(address, port), 16);
        }
        owner = binding;
        interactionID = id;
        token = UUID.randomUUID().toString() + UUID.randomUUID();
        guestListener = server;
        origins.addAll(capabilityOrigins(ip, port));
        if (server != null) {
            final ServerSocket serving = server;
            Thread listener = new Thread(() -> {
                try {
                    while (!serving.isClosed()) {
                        Socket client = serving.accept();
                        // Guest requests never inherit the active playback lease.
                        CONNECTIONS.execute(() -> FongMiCompatProxyServer.handle(client, null));
                    }
                } catch (IOException ignored) { }
            }, "okvideo-configuration-proxy");
            listener.setDaemon(true);
            listener.start();
        }
    }

    /** Offline/connecting guests still have the existing loopback listener.
     * An empty guest address is not a cookie origin and must not poison all
     * otherwise valid capability writes. No additional listener is opened. */
    static java.util.Set<String> capabilityOrigins(String ip, int port) {
        java.util.Set<String> values = new java.util.LinkedHashSet<>();
        for (String host : new String[]{ip == null ? "" : ip.trim(), "127.0.0.1", "localhost"}) {
            if (!host.isEmpty()) values.add("http://" + (host.contains(":") ? "[" + host + "]" : host) + ":" + port);
        }
        return values;
    }

    static synchronized boolean allowsClose(String id, String page) {
        okhttp3.HttpUrl url = page == null ? null : okhttp3.HttpUrl.parse(page);
        if (url == null || !id.equals(interactionID) || owner == null
                || !BridgeInteractionRegistry.ownsLatest(id) || BridgeInteractionRegistry.terminal(id)) return false;
        String path = url.encodedPath();
        if (!path.equals("/proxy") && !path.startsWith("/proxy/")) return false;
        return origins.stream().map(okhttp3.HttpUrl::parse).anyMatch(origin -> origin != null
                && origin.scheme().equals(url.scheme()) && origin.host().equals(url.host()) && origin.port() == url.port());
    }

    static boolean hasCapability(Map<String, String> headers) {
        return capability(headers) != null;
    }

    static synchronized BridgeProviderOwnerRegistry.Binding resolve(Map<String, String> headers) {
        String received = capability(headers);
        if (owner == null || received == null || !token.equals(received)
                || !BridgeInteractionRegistry.ownsLatest(interactionID)
                || BridgeInteractionRegistry.terminal(interactionID)) return null;
        return owner;
    }

    private static String capability(Map<String, String> headers) {
        String cookie = headers.get("cookie");
        if (cookie == null) return null;
        for (String entry : cookie.split(";")) {
            String part = entry.trim();
            if (part.startsWith(COOKIE + "=")) return part.substring(COOKIE.length() + 1);
        }
        return null;
    }

    static synchronized void release(String id) {
        if (id.equals(interactionID)) close();
    }

    private static void close() {
        if (guestListener != null) try { guestListener.close(); } catch (IOException ignored) { }
        guestListener = null;
        owner = null;
        token = "";
        interactionID = "";
        origins.clear();
    }
}
