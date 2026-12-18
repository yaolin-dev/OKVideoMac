package com.okvideomac.dexbridge;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.URI;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketException;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CancellationException;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import okhttp3.OkHttpClient;
import okhttp3.Call;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;

final class BridgeServer {
    static final int PORT = 9978;
    private static final String TAG = "OKVideoDexBridge";
    private static final int MAX_BODY_BYTES = 8 * 1024 * 1024;
    // The Mac client can issue 20 provider calls at once. Keep additional
    // workers available for health, authorization UI, and playback proxy
    // requests so a saturated search cannot make the bridge appear dead.
    private static final int PROVIDER_THREAD_COUNT = 24;
    private static final int MEDIA_THREAD_COUNT = 12;
    // Connection/control work is isolated from provider invocations and
    // long-lived movie streams. A slow stream can no longer consume every
    // health/state/cancel worker.
    private static final ExecutorService CONNECTIONS =
            Executors.newCachedThreadPool();
    private static final ExecutorService PROVIDER_WORKERS =
            Executors.newFixedThreadPool(PROVIDER_THREAD_COUNT);
    private static final ExecutorService MEDIA_WORKERS =
            Executors.newFixedThreadPool(MEDIA_THREAD_COUNT);
    private static final Map<String, Future<?>> INTERACTION_WORKERS =
            new ConcurrentHashMap<>();
    private static final SearchRequestRegistry SEARCH_REQUESTS = new SearchRequestRegistry();
    private static final Map<String, InteractionWorkerExit> INTERACTION_EXITS =
            new ConcurrentHashMap<>();
    /**
     * Serializes the registry's latest pointer, the UI owner, and the one
     * cancellable provider invocation associated with an interaction.
     *
     * <p>Those three pieces used to be updated independently. A duplicate
     * /invoke could overwrite the tracked Future while both provider calls
     * continued to run, and an A -> B race could install A's worker after B
     * had already released it. Keeping the lifecycle transition and worker
     * claim under one lock makes retry and supersede behavior deterministic.</p>
     */
    private static final Object INTERACTION_LIFECYCLE_LOCK = new Object();
    private static final OkHttpClient MEDIA_CLIENT = new OkHttpClient.Builder()
            .followRedirects(true)
            .followSslRedirects(true)
            .retryOnConnectionFailure(true)
            .connectTimeout(15, TimeUnit.SECONDS)
            // A movie stream can legitimately remain open for hours. Range
            // requests still provide bounded transfers when the player seeks.
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
            .build();
    // Provider-owned sessions follow redirects explicitly so credential and
    // custom provider headers can be stripped before crossing an origin
    // boundary. OkHttp's automatic redirect handling removes Authorization,
    // but intentionally retains caller-supplied Cookie/custom headers.
    private static final OkHttpClient SESSION_MEDIA_CLIENT =
            new OkHttpClient.Builder()
                    .followRedirects(false)
                    .followSslRedirects(false)
                    .retryOnConnectionFailure(true)
                    .connectTimeout(15, TimeUnit.SECONDS)
                    .readTimeout(0, TimeUnit.MILLISECONDS)
                    .writeTimeout(15, TimeUnit.SECONDS)
                    .build();
    private static final int MAX_MEDIA_REDIRECTS = 10;
    private static final String[] FORWARDED_MEDIA_REQUEST_HEADERS = {
            "range",
            "if-range",
            "user-agent",
            "referer",
            "cookie",
            "authorization",
            "origin",
            "accept",
            "accept-language"
    };
    private static final String[] FORWARDED_MEDIA_RESPONSE_HEADERS = {
            "Content-Range",
            "Accept-Ranges",
            "Content-Disposition",
            "Cache-Control",
            "ETag",
            "Last-Modified"
    };
    /**
     * Listener lifecycle is independent from the Activity lifecycle.  In
     * particular, a failed bind must not leave the process permanently
     * looking "started": the Mac retries by delivering a new intent to the
     * already-existing BridgeActivity.
     */
    private static final Object SERVER_LIFECYCLE_LOCK = new Object();
    private static volatile boolean started;
    private static volatile boolean starting;
    private static volatile ServerSocket listener;
    private static long listenerGeneration;
    private static volatile String runtimeGeneration = "";

    private BridgeServer() {
    }

    static void start(Context context) {
        final Context application = context.getApplicationContext();
        final long generation;
        synchronized (SERVER_LIFECYCLE_LOCK) {
            ServerSocket active = listener;
            if (started && active != null && !active.isClosed()) return;
            if (starting) return;
            started = false;
            starting = true;
            generation = ++listenerGeneration;
        }
        // CatVod/FongMi Spider code calls Proxy.getUrl() while playerContent
        // is still resolving. Its process-local endpoint must therefore be
        // available before any secure Mac media session can exist.
        try {
            FongMiCompatProxyServer.ensureStarted(application);
        } catch (IOException error) {
            // playerContent performs one bounded, synchronous recovery. Keep
            // the RPC listener available so the Mac receives that classified
            // failure instead of treating the entire Android runtime as dead.
            Log.e(TAG, "TVBox compatibility proxy unavailable", error);
        }
        Thread thread = new Thread(
                () -> serve(application, generation),
                "okvideo-dex-rpc"
        );
        thread.setDaemon(false);
        thread.start();
    }

    static void setRuntimeGeneration(String generation) {
        runtimeGeneration = generation == null ? "" : generation;
    }

    private static void serve(Context context, long generation) {
        ServerSocket server = null;
        try {
            server = new ServerSocket(
                    PORT,
                    64,
                    InetAddress.getByName("127.0.0.1")
            );
            synchronized (SERVER_LIFECYCLE_LOCK) {
                if (generation != listenerGeneration) {
                    closeQuietly(server);
                    return;
                }
                listener = server;
                started = true;
                starting = false;
                SERVER_LIFECYCLE_LOCK.notifyAll();
            }
            Log.i(TAG, "Listening on 127.0.0.1:" + PORT);
            while (!server.isClosed()) {
                Socket socket = server.accept();
                synchronized (SERVER_LIFECYCLE_LOCK) {
                    if (generation != listenerGeneration) {
                        closeQuietly(socket);
                        break;
                    }
                }
                CONNECTIONS.execute(() -> handle(context, socket));
            }
        } catch (Throwable error) {
            synchronized (SERVER_LIFECYCLE_LOCK) {
                if (generation == listenerGeneration) {
                    Log.e(TAG, "RPC server stopped", error);
                }
            }
        } finally {
            closeQuietly(server);
            synchronized (SERVER_LIFECYCLE_LOCK) {
                if (generation == listenerGeneration) {
                    if (listener == server) listener = null;
                    started = false;
                    starting = false;
                    SERVER_LIFECYCLE_LOCK.notifyAll();
                }
            }
        }
    }

    static boolean listenerReadyForTests() {
        ServerSocket active = listener;
        return started && active != null && !active.isClosed();
    }

    static boolean listenerStartingForTests() {
        return starting;
    }

    static void stopListenerForTests() {
        ServerSocket active;
        synchronized (SERVER_LIFECYCLE_LOCK) {
            listenerGeneration++;
            active = listener;
            listener = null;
            started = false;
            starting = false;
            SERVER_LIFECYCLE_LOCK.notifyAll();
        }
        closeQuietly(active);
        FongMiCompatProxyServer.stopForTests();
    }

    private static void closeQuietly(ServerSocket socket) {
        if (socket == null) return;
        try {
            socket.close();
        } catch (Throwable ignored) {
        }
    }

    private static void closeQuietly(Socket socket) {
        if (socket == null) return;
        try {
            socket.close();
        } catch (Throwable ignored) {
        }
    }

    private static void handle(Context context, Socket socket) {
        try (Socket client = socket;
             BufferedInputStream input = new BufferedInputStream(client.getInputStream());
             BufferedOutputStream output = new BufferedOutputStream(client.getOutputStream())) {
            client.setSoTimeout(15_000);
            // Range reads alternate small headers and ready media bytes. Do
            // not hold the first body packet behind delayed acknowledgements
            // on the loopback/ADB transport.
            client.setTcpNoDelay(true);
            String requestInteractionID = "";
            try {
                String requestLine = readLine(input);
                String[] request = requestLine.split(" ", 3);
                if (request.length < 2) {
                    writeJSON(output, 400, failure("Malformed request"));
                    return;
                }
                Map<String, String> headers = readHeaders(input);
                String method = request[0].toUpperCase(Locale.ROOT);
                String target = request[1];
                String path = requestPath(target);
                // ProxyOrigin probes the historical host port before returning
                // its local media URL. This is a literal, stateless liveness
                // check only; every media/proxy route below still requires its
                // exact session owner. Never dispatch this probe to a provider.
                if (ProxyOriginPortCheck.accepts(method, target)) {
                    writeBytes(output, 200, "text/plain; charset=utf-8",
                            "ok".getBytes(StandardCharsets.UTF_8));
                    return;
                }
                if ("GET".equals(method) && "/health".equals(path)) {
                    JSONObject health = new JSONObject();
                    health.put("ok", true);
                    health.put(
                            "version",
                            context.getPackageManager()
                                    .getPackageInfo(context.getPackageName(), 0)
                                    .versionName
                    );
                    health.put("generation", runtimeGeneration);
                    health.put("interactionSchemaVersion", 5);
                    health.put(
                            "interactionCapabilities",
                            new JSONArray()
                                    .put("scopedActionSession")
                                    .put("separateReturnSurfaceEvents")
                                    .put("playbackUIHandoff")
                                    .put("requestScopedSurfaceLease")
                                    .put("explicitUserCompletion")
                                    .put("sessionDialogBounds")
                                    .put("sessionDialogStack")
                                    .put("sessionLogicalDialogLayers")
                                    .put("dialogCaptureGuardBand")
                                    .put("dialogCropPassthrough")
                                    .put("fullSurfaceFallback")
                                    .put("dialogUnicodeInput")
                    );
                    health.put(
                            "tvboxProxyReady",
                            FongMiCompatProxyServer.ready()
                    );
                    health.put(
                            "uiCapabilities",
                            new JSONArray()
                                    .put("hierarchy")
                                    .put("geometry")
                                    .put("toggleState")
                                    .put("pickerState")
                                    .put("sliderState")
                                    .put("secureInputRedaction")
                    );
                    writeJSON(output, 200, health);
                    return;
                }
                if ("GET".equals(method)
                        && "/v1/runtime/continuity".equals(path)) {
                    PackageInfo packageInfo = context.getPackageManager()
                            .getPackageInfo(context.getPackageName(), 0);
                    JSONObject continuity = new JSONObject();
                    continuity.put("ok", true);
                    continuity.put("runtimeSchemaVersion", 1);
                    continuity.put("applicationId", context.getPackageName());
                    continuity.put("versionCode", packageInfo.versionCode);
                    continuity.put("firstInstallTime", packageInfo.firstInstallTime);
                    continuity.put("lastUpdateTime", packageInfo.lastUpdateTime);
                    continuity.put("uid", context.getApplicationInfo().uid);
                    continuity.put(
                            "dataDirectoryFingerprint",
                            sha256(context.getApplicationInfo().dataDir)
                    );
                    continuity.put(
                            "authorizationStorageFingerprint",
                            BridgeAuthorizationStorageFingerprint.capture(context)
                    );
                    writeJSON(output, 200, continuity);
                    return;
                }
                if ("POST".equals(method) && "/v1/source-network".equals(path)) {
                    String token = SourceNetworkRelay.create(context, readJSONPayload(input, headers, 512 * 1024));
                    writeJSON(output, 200, new JSONObject().put("ok", true).put("token", token));
                    return;
                }
                if (path.startsWith(SourceNetworkRelay.PREFIX)) {
                    String token = path.substring(SourceNetworkRelay.PREFIX.length());
                    if (token.matches("[a-fA-F0-9-]{36}")) {
                        SourceNetworkRelay.serve(client, input, output, token, method, headers);
                        return;
                    }
                }
                if ("POST".equals(method) && "/v1/media-failure".equals(path)) {
                    String id = readJSONPayload(input, headers, 1024).optString("sessionID", "");
                    if (!id.matches("[a-fA-F0-9-]{36}")) throw new IOException("Invalid media capability");
                    BridgeMediaSessionRegistry.Session selected = BridgeMediaSessionRegistry.get(id);
                    JSONObject result = new JSONObject().put("ok", true);
                    if (selected == null) result.put("failure", new JSONObject().put("kind", "session_expired").put("status", 410).put("ageMilliseconds", 0));
                    else {
                        MediaFailureState.Failure failure = selected.failures.current();
                        if (failure == null) result.put("failure", JSONObject.NULL);
                        else result.put("failure", new JSONObject().put("kind", failure.kind).put("status", failure.status)
                                .put("sequence", failure.sequence).put("ageMilliseconds", selected.failures.age(failure)));
                    }
                    writeJSON(output, 200, result);
                    return;
                }
                if ("POST".equals(method) && "/v1/media-network".equals(path)) {
                    JSONObject payload = readJSONPayload(input, headers, 131072);
                    URI source = requireHTTPMediaURI(payload.optString("url", ""));
                    String host = source.getHost().toLowerCase(Locale.ROOT);
                    boolean localCapability = ("127.0.0.1".equals(host) || "localhost".equals(host) || "::1".equals(host) || "[::1]".equals(host))
                            && (source.getPort() == PORT || source.getPort() == 19978);
                    MediaRequestNetworkPolicy policy = MediaRequestNetworkPolicy.decode(payload.optString("policy", ""));
                    if (payload.has("sourceNetworkToken")) policy = policy.withSource(SourceNetworkRelay.get(payload.getString("sourceNetworkToken")));
                    if (!localCapability && policy.source == null) throw new IOException("Expected local media capability");
                    BridgeMediaSessionRegistry.Session selected;
                    String mediaPath = source.getPath();
                    if (!localCapability) {
                        URI remote = requireRemoteMediaURI(source.toString());
                        selected = BridgeMediaSessionRegistry.remoteWithNetworkPolicy(remote.toString(), payload.optJSONObject("headers"), policy);
                    } else if ("/v1/media".equals(mediaPath)) {
                        URI remote = requireRemoteMediaURI(parseQuery(source.toString()).get("url"));
                        selected = BridgeMediaSessionRegistry.remoteWithNetworkPolicy(remote.toString(), payload.optJSONObject("headers"), policy);
                    } else {
                        String prefix = mediaPath.startsWith("/proxy/media/") ? "/proxy/media/" : "/v1/media-sessions/";
                        if (!mediaPath.startsWith(prefix)) throw new IOException("Invalid media capability");
                        String id = mediaPath.substring(prefix.length());
                        if (!id.matches("[a-fA-F0-9-]{36}")) throw new IOException("Invalid media capability");
                        selected = BridgeMediaSessionRegistry.withNetworkPolicy(id, policy);
                    }
                    // Only the host-created capability opts into the full-duplex mpv contract.
                    selected.cancelOnDisconnect = payload.optBoolean("cancelOnDisconnect", false);
                    writeJSON(output, 200, new JSONObject().put("ok", true).put("path", "/proxy/media/" + selected.id));
                    return;
                }
                if (path.startsWith(BridgeTimeshiftSessionRegistry.PREFIX) && "GET".equals(method)) {
                    writeTimeshift(context, client, input, output,
                            path.substring(BridgeTimeshiftSessionRegistry.PREFIX.length()), parseQuery(target));
                    return;
                }
                if (path.startsWith("/proxy/media/")
                        && ("GET".equals(method) || "HEAD".equals(method))) {
                    runMedia(() -> writeSessionMedia(
                                context,
                                client, input, output,
                                path.substring("/proxy/media/".length()),
                                headers,
                                parseQuery(target),
                                "HEAD".equals(method)
                    ));
                    return;
                }
                if (path.startsWith("/v1/media-sessions/")
                        && ("GET".equals(method) || "HEAD".equals(method))) {
                    runMedia(() -> writeSessionMedia(
                                context,
                                client, input, output,
                                path.substring("/v1/media-sessions/".length()),
                                headers,
                                parseQuery(target),
                                "HEAD".equals(method)
                    ));
                    return;
                }
                if (target.startsWith("/v1/media?")
                        && ("GET".equals(method) || "HEAD".equals(method))) {
                    runMedia(() -> writeDirectMedia(
                                output,
                                parseQuery(target).get("url"),
                                headers,
                                "HEAD".equals(method)
                    ));
                    return;
                }
                if ("POST".equals(method) && "/v1/interactions".equals(path)) {
                    JSONObject payload = readJSONPayload(input, headers, MAX_BODY_BYTES);
                    String interactionID = beginAndActivateInteraction(
                            context,
                            payload.optString("interactionID", ""),
                            payload.optString("kind", "configuration"),
                            payload.optString("method", "")
                    );
                    if (!acceptsInvocation(interactionID)) {
                        writeJSON(
                                output,
                                409,
                                staleInteraction(interactionID)
                        );
                        return;
                    }
                    writeJSON(output, 200, BridgeInteractionRegistry.state(interactionID));
                    return;
                }
                String stateInteraction = interactionID(path, "/state");
                if ("GET".equals(method) && stateInteraction != null) {
                    writeJSON(
                            output,
                            200,
                            withProviderOwner(
                                    BridgeActivity.uiState(
                                            context,
                                            stateInteraction
                                    ),
                                    stateInteraction
                            )
                    );
                    return;
                }
                String eventsInteraction = interactionID(path, "/events");
                if ("GET".equals(method) && eventsInteraction != null) {
                    writeJSON(
                            output,
                            200,
                            BridgeInteractionRegistry.events(
                                    eventsInteraction,
                                    eventSequenceAfter(target)
                            )
                    );
                    return;
                }
                String webInteraction = interactionID(path, "/web");
                if ("POST".equals(method) && webInteraction != null) {
                    JSONObject payload = readJSONPayload(input, headers, MAX_BODY_BYTES);
                    String url = BridgeInteractionRegistry.webLink(webInteraction,
                            payload.optInt("index", -1));
                    BridgeActionActivity activity = BridgeActionActivity.currentActivity();
                    boolean accepted = url != null && activity != null
                            && BridgeActionActivity.isReadyFor(webInteraction);
                    if (accepted) accepted = BridgeConfigurationWebView.show(activity, webInteraction, url);
                    JSONObject state = BridgeActivity.uiState(context, webInteraction);
                    state.put("webAccepted", accepted);
                    if (!accepted) state.put("webError", BridgeConfigurationWebView.unavailableMessage());
                    writeJSON(output, accepted ? 200 : 409, state);
                    return;
                }
                String textInteraction = interactionID(path, "/text");
                if ("POST".equals(method) && textInteraction != null) {
                    JSONObject payload = readJSONPayload(
                            input,
                            headers,
                            MAX_BODY_BYTES
                    );
                    boolean accepted = BridgeActionActivity.commitTextIfOwnedBy(
                            textInteraction,
                            payload.optString("windowID", ""),
                            payload.optLong("windowRevision", 0L),
                            payload.optString("text", "")
                    );
                    JSONObject state = withProviderOwner(
                            BridgeActivity.uiState(context, textInteraction),
                            textInteraction
                    );
                    state.put("textAccepted", accepted);
                    writeJSON(output, accepted ? 200 : 409, state);
                    return;
                }
                String cancelInteraction = interactionID(path, "/cancel");
                if ("POST".equals(method) && cancelInteraction != null) {
                    String cancelReason = headers.get(
                            "x-okvideo-cancel-reason"
                    );
                    BridgeInteractionRegistry.cancel(
                            cancelInteraction,
                            cancelReason == null
                                    ? "hostRequested"
                                    : cancelReason
                    );
                    boolean dismissed = releaseTerminalInteraction(
                            context,
                            cancelInteraction
                    );
                    boolean workerStopped = awaitInteractionWorkerStopped(
                            cancelInteraction,
                            1_500L
                    );
                    JSONObject state = BridgeInteractionRegistry.state(
                            cancelInteraction
                    );
                    state.put("dismissed", dismissed);
                    state.put("workerStopped", workerStopped);
                    state.put("requiresBridgeRestart", !workerStopped);
                    writeJSON(
                            output,
                            200,
                            state
                    );
                    return;
                }
                String completeInteraction = interactionID(path, "/complete");
                if ("POST".equals(method) && completeInteraction != null) {
                    JSONObject state = BridgeInteractionRegistry
                            .confirmCompleted(completeInteraction);
                    if (state.optBoolean("terminal", false)) {
                        boolean dismissed = releaseTerminalInteraction(
                                context,
                                completeInteraction
                        );
                        state = BridgeInteractionRegistry.state(
                                completeInteraction
                        );
                        state.put("dismissed", dismissed);
                        state.put("confirmationAccepted", true);
                    }
                    writeJSON(output, 200, state);
                    return;
                }
                if ("GET".equals(method) && "/v1/ui/state".equals(path)) {
                    String latest = BridgeInteractionRegistry.latestID();
                    writeJSON(
                            output,
                            200,
                            withProviderOwner(
                                    BridgeActivity.uiState(context, latest),
                                    latest
                            )
                    );
                    return;
                }
                if ("POST".equals(method) && "/v1/ui/dismiss".equals(path)) {
                    String latest = BridgeInteractionRegistry.latestID();
                    JSONObject state = BridgeActivity.dismissUI(
                            context,
                            latest
                    );
                    boolean workerStopped = awaitInteractionWorkerStopped(
                            latest,
                            1_500L
                    );
                    state.put("workerStopped", workerStopped);
                    state.put("requiresBridgeRestart", !workerStopped);
                    writeJSON(
                            output,
                            200,
                            state
                    );
                    return;
                }
                if (target.startsWith("/proxy")
                        && ("GET".equals(method)
                        || "HEAD".equals(method)
                        || "POST".equals(method))) {
                    Map<String, String> params = parseQuery(target);
                    String mediaSessionID = params.remove("mediaSessionID");
                    BridgeMediaSessionRegistry.Session mediaSession =
                            BridgeMediaSessionRegistry.get(mediaSessionID);
                    if (mediaSession == null) {
                        writeJSON(
                                output,
                                410,
                                failure("Media session expired or missing")
                        );
                        return;
                    }
                    if (mediaSession.owner == null) {
                        writeJSON(
                                output,
                                409,
                                failure("Media session has no provider owner")
                        );
                        return;
                    }
                    params.putAll(headers);
                    Object[] response = runProvider(
                            () -> DexSpiderRegistry.get(context).proxy(
                                    mediaSession.owner,
                                    params
                            )
                    );
                    Log.i(
                            TAG,
                            "Spider proxy request="
                                    + UUID.randomUUID().toString().substring(0, 8)
                                    + " status="
                                    + (response != null && response.length > 0
                                            ? String.valueOf(response[0])
                                            : "missing")
                                    + " range=" + headers.containsKey("range")
                                    + " cookie=" + headers.containsKey("cookie")
                                    + " referer=" + headers.containsKey("referer")
                                    + " authorization="
                                    + headers.containsKey("authorization")
                    );
                    if (!validProxyResponse(response)) {
                        writeJSON(
                                output,
                                502,
                                failure("Spider internal proxy failed")
                        );
                        return;
                    }
                    writeProxy(output, response, "HEAD".equals(method));
                    return;
                }
                if ("POST".equals(method) && path.startsWith("/v1/search/")
                        && path.endsWith("/cancel")) {
                    String searchID = path.substring("/v1/search/".length(), path.length() - "/cancel".length());
                    JSONObject result = new JSONObject();
                    result.put("ok", true);
                    result.put("interrupted", SEARCH_REQUESTS.cancel(searchID));
                    writeJSON(output, 200, result);
                    return;
                }
                if (!"POST".equals(method) || !"/v1/invoke".equals(target)) {
                    writeJSON(output, 404, failure("Not found"));
                    return;
                }
                int length = parseLength(headers.get("content-length"));
                if (length < 0 || length > MAX_BODY_BYTES) {
                    writeJSON(output, 413, failure("Invalid request size"));
                    return;
                }
                byte[] body = readExactly(input, length);
                JSONObject payload = new JSONObject(new String(body, StandardCharsets.UTF_8));
                String interactionID = payload.optString("interactionID", "").trim();
                // Keep the request identity even if admission or the provider
                // throws. Failure responses must never become unscoped.
                requestInteractionID = interactionID;
                String searchRequestID = "search".equals(payload.optString("method"))
                        ? payload.optString("searchRequestID", "").trim() : "";
                boolean interactive = payload.optBoolean(
                        "monitorsAuthorization",
                        false
                ) || !interactionID.isEmpty();
                if (interactive) {
                    interactionID = beginAndActivateInteraction(
                            context,
                            interactionID,
                            payload.optString(
                                    "interactionKind",
                                    payload.optString("actionType", "configuration")
                            ),
                            payload.optString("method", "")
                    );
                    requestInteractionID = interactionID;
                    if (!acceptsInvocation(interactionID)) {
                        writeJSON(
                                output,
                                409,
                                staleInteraction(interactionID)
                        );
                        return;
                    }
                    payload.put("interactionID", interactionID);
                    BridgeInteractionRegistry.configureUICompletion(interactionID,
                            DexSpiderRegistry.observesOptionalUI(payload, payload.optString("method", ""))
                                    && payload.has("configurationSelectionText"));
                }
                Object result;
                Future<Object> invocation = null;
                try {
                    final JSONObject invokePayload = payload;
                    if (interactive) {
                        invocation = claimInteractionWorker(
                                interactionID,
                                () -> BridgePlaybackAuthorization.invoke(context, invokePayload,
                                        () -> DexSpiderRegistry.get(context).invoke(invokePayload))
                        );
                        if (invocation == null) {
                            writeJSON(
                                    output,
                                    409,
                                    staleInteraction(interactionID)
                            );
                            return;
                        }
                    } else if (!searchRequestID.isEmpty()) {
                        final long queuedAt = System.nanoTime();
                        invocation = SEARCH_REQUESTS.submit(searchRequestID, PROVIDER_WORKERS, () -> {
                            long startedAt = System.nanoTime();
                            try { return DexSpiderRegistry.get(context).invoke(invokePayload); }
                            finally {
                                if (invokePayload.optBoolean("searchDiagnostics", false)) {
                                    Log.i(TAG, "search_timing id=" + searchRequestID
                                            + " queue_ms=" + (startedAt - queuedAt) / 1_000_000
                                            + " execute_ms=" + (System.nanoTime() - startedAt) / 1_000_000);
                                }
                            }
                        });
                    } else {
                        invocation = PROVIDER_WORKERS.submit(
                                () -> DexSpiderRegistry.get(context).invoke(
                                        invokePayload
                                )
                        );
                    }
                    result = await(invocation);
                    if (interactive) BridgeInteractionRegistry.prepareUIResult(interactionID, result);
                    boolean explicitWeb = interactive && "action".equals(payload.optString("method", ""))
                            && BridgeConfigurationWebView.openResult(context, interactionID, result);
                    if (interactive && DexSpiderRegistry.observesOptionalUI(
                            payload, payload.optString("method", ""))) {
                        // Configuration providers can return a placeholder and
                        // post their Dialog after the first Activity transition
                        // (the real web-entry provider does this). Do not tear
                        // down its owner during that handoff. Ordinary movie
                        // details keep the existing short observation window.
                        long settleMillis = payload.has("configurationSelectionText") ? 1500L : 400L;
                        long deadline = android.os.SystemClock.uptimeMillis() + settleMillis;
                        do {
                            JSONObject surface = BridgeActivity.uiState(context, interactionID);
                            if (surface.optBoolean("uiObserved", false)
                                    || surface.optBoolean("surfaceDelegated", false)
                                    || surface.optBoolean("terminal", false)) break;
                            Thread.sleep(25L);
                        } while (android.os.SystemClock.uptimeMillis() < deadline);
                        BridgeInteractionRegistry.setWebLinks(interactionID,
                                BridgeConfigurationWebView.linksFromResult(result));
                        JSONObject observed = BridgeActivity.uiState(context, interactionID);
                        String selectedWebLink = BridgeConfigurationWebView.selectedWebLink(payload, result);
                        if (!explicitWeb && selectedWebLink != null
                                && !observed.optBoolean("uiObserved", false)
                                && !observed.optBoolean("surfaceDelegated", false)
                                && !observed.optBoolean("terminal", false)) {
                            BridgeActionActivity activity = BridgeActionActivity.currentActivity();
                            if (activity == null || !BridgeActionActivity.isReadyFor(interactionID)) {
                                throw new IllegalStateException("Configuration page host is unavailable");
                            }
                            // Reserve the UI before posting to main. Otherwise
                            // invocationReturned would retire this exact owner
                            // while its WebView is still queued for creation.
                            BridgeInteractionRegistry.expectProviderUI(interactionID);
                            if (!BridgeConfigurationWebView.show(activity, interactionID, selectedWebLink)) {
                                throw new IllegalStateException(BridgeConfigurationWebView.unavailableMessage());
                            }
                            BridgeActivity.uiState(context, interactionID);
                        }
                    }
                    if (interactive) {
                        boolean playback = "play".equals(
                                payload.optString("method", "")
                        );
                        String providerMessage =
                                DexSpiderRegistry.providerMessage(result);
                        if (!providerMessage.isEmpty()) {
                            BridgeInteractionRegistry.recordEvent(
                                    interactionID,
                                    "providerMessage",
                                    providerMessage
                            );
                        }
                        JSONObject returned = !playback
                                || providerMessage.isEmpty()
                                ? BridgeInteractionRegistry.invocationReturned(
                                        interactionID,
                                        isTerminalPlaybackResult(payload, result)
                                )
                                : BridgeInteractionRegistry.failedProviderMessage(
                                        interactionID,
                                        providerMessage
                                );
                        // A newer ActionSession may supersede this provider
                        // after the worker has produced a value but before the
                        // RPC thread publishes it. Never leak that late return
                        // into the new session (or back to a retrying client).
                        if (!returned.optBoolean("returnAccepted", false)) {
                            writeJSON(
                                    output,
                                    409,
                                    staleInteraction(interactionID)
                            );
                            return;
                        }
                        if (returned.optBoolean("terminal", false)) {
                            releaseTerminalInteraction(context, interactionID);
                        }
                    }
                } catch (CancellationException error) {
                    if (interactive) {
                        BridgeInteractionRegistry.cancel(
                                interactionID,
                                "workerCancelled"
                        );
                        releaseTerminalInteraction(context, interactionID);
                    }
                    throw error;
                } catch (Throwable error) {
                    if (interactive) {
                        if (!BridgeInteractionRegistry.terminal(interactionID)) {
                            BridgeInteractionRegistry.failed(
                                    interactionID, safeMessage(error), BridgeInvocationFailure.kind(error)
                            );
                        }
                        releaseTerminalInteraction(context, interactionID);
                    }
                    throw error;
                }
                JSONObject response = new JSONObject();
                response.put("ok", true);
                response.put("result", result);
                // Host-observed lifecycle evidence travels outside the untrusted
                // provider JSON. Swift consumes it only on the Java/Dex path.
                if (interactive && "detail".equals(payload.optString("method"))
                        && BridgeInteractionRegistry.hasProviderFinish(interactionID)) {
                    response.put("selectionEffect", "providerFinished");
                }
                if (interactive) {
                    response.put("interactionID", interactionID);
                    response.put(
                            "interaction",
                            BridgeInteractionRegistry.state(interactionID)
                    );
                }
                writeJSON(output, 200, response);
            } catch (Throwable error) {
                if (error instanceof MediaResponseCommittedException) {
                    MediaResponseCommittedException committed =
                            (MediaResponseCommittedException) error;
                    Throwable cause = committed.getCause();
                    Log.w(
                            TAG,
                            "Media relay ended after response started"
                                    + " category=" + committed.category
                                    + " bytes=" + committed.bytesWritten
                                    + " cause=" + DashResumingInputStream.cause(cause instanceof MediaRelay.Failure ? cause.getCause() : cause)
                                    + " error="
                                    + (cause == null
                                    ? error.getClass().getSimpleName()
                                    : cause.getClass().getSimpleName())
                    );
                    return;
                }
                Log.e(TAG, "RPC request failed", error);
                JSONObject failed = failure(safeMessage(error));
                failed.put("failureKind", BridgeInvocationFailure.kind(error));
                if (!requestInteractionID.isEmpty()) {
                    failed.put("interactionID", requestInteractionID);
                    failed.put("interaction", BridgeInteractionRegistry.state(requestInteractionID));
                }
                writeJSON(output, 500, failed);
            }
        } catch (Throwable error) {
            if (isClientDisconnect(error)) {
                Log.d(
                        TAG,
                        "RPC client disconnected: "
                                + error.getClass().getSimpleName()
                );
            } else {
                Log.e(TAG, "RPC connection failed", error);
            }
        }
    }

    private static boolean isClientDisconnect(Throwable error) {
        Throwable current = error;
        while (current != null) {
            if (current instanceof EOFException
                    || current instanceof SocketException) {
                return true;
            }
            String message = current.getMessage();
            if (message != null) {
                String normalized = message.toLowerCase(Locale.ROOT);
                if (normalized.contains("broken pipe")
                        || normalized.contains("connection reset")
                        || normalized.contains("socket closed")) {
                    return true;
                }
            }
            current = current.getCause();
        }
        return false;
    }

    private static String sha256(String value) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] bytes = digest.digest(
                    (value == null ? "" : value).getBytes(StandardCharsets.UTF_8)
            );
            StringBuilder output = new StringBuilder(64);
            for (byte item : bytes) {
                output.append(String.format("%02x", item & 0xff));
            }
            return output.toString();
        } catch (Throwable ignored) {
            return "";
        }
    }

    private static JSONObject readJSONPayload(
            BufferedInputStream input,
            Map<String, String> headers,
            int maximum
    ) throws Exception {
        int length = parseLength(headers.get("content-length"));
        if (length < 0 || length > maximum) {
            throw new IOException("Invalid request size");
        }
        if (length == 0) return new JSONObject();
        return new JSONObject(
                new String(readExactly(input, length), StandardCharsets.UTF_8)
        );
    }

    static boolean isTerminalPlaybackResult(
            JSONObject payload,
            Object result
    ) {
        return payload != null
                && "play".equals(payload.optString("method", ""))
                && DexSpiderRegistry.isPlayableResult(result);
    }

    private static boolean acceptsInvocation(String interactionID) {
        return BridgeInteractionRegistry.ownsLatest(interactionID)
                && !BridgeInteractionRegistry.terminal(interactionID);
    }

    private static JSONObject staleInteraction(String interactionID) {
        JSONObject result = BridgeInteractionRegistry.state(interactionID);
        try {
            result.put("ok", false);
            result.put("error", "Interaction is no longer current");
        } catch (Throwable ignored) {
        }
        return result;
    }

    static String beginAndActivateInteraction(
            Context context,
            String requestedInteractionID,
            String kind,
            String method
    ) {
        synchronized (INTERACTION_LIFECYCLE_LOCK) {
            String previous = BridgeInteractionRegistry.latestID();
            String current = BridgeInteractionRegistry.begin(
                    requestedInteractionID,
                    kind,
                    method
            );
            if (!acceptsInvocation(current)) return current;
            if (!previous.equals(current)) {
                if (!previous.isEmpty()) {
                    releaseInteractionResourcesLocked(context, previous);
                }
                BridgeActivity.beginInteraction(current);
            }
            return current;
        }
    }

    /** Claims the one provider invocation for an interaction. */
    @SuppressWarnings("unchecked")
    static Future<Object> claimInteractionWorker(
            String interactionID,
            Callable<Object> operation
    ) {
        String id = interactionID == null ? "" : interactionID.trim();
        if (id.isEmpty() || operation == null) return null;
        synchronized (INTERACTION_LIFECYCLE_LOCK) {
            if (!acceptsInvocation(id)) return null;
            Future<?> existing = INTERACTION_WORKERS.get(id);
            if (existing != null) return (Future<Object>) existing;
            InteractionWorkerExit exit = new InteractionWorkerExit();
            FutureTask<Object> claimed = new FutureTask<>(() -> {
                if (!exit.begin()) throw new CancellationException(
                        "Interaction cancelled before provider invocation"
                );
                try {
                    return operation.call();
                } finally {
                    exit.finish();
                }
            });
            INTERACTION_EXITS.put(id, exit);
            INTERACTION_WORKERS.put(id, claimed);
            PROVIDER_WORKERS.execute(claimed);
            return claimed;
        }
    }

    static void trackInteractionWorker(
            String interactionID,
            Future<?> worker
    ) {
        String id = interactionID == null ? "" : interactionID.trim();
        if (!id.isEmpty() && worker != null) {
            synchronized (INTERACTION_LIFECYCLE_LOCK) {
                INTERACTION_WORKERS.putIfAbsent(id, worker);
            }
        }
    }

    static boolean cancelInteractionWorker(String interactionID) {
        String id = interactionID == null ? "" : interactionID.trim();
        synchronized (INTERACTION_LIFECYCLE_LOCK) {
            return cancelInteractionWorkerLocked(id);
        }
    }

    static boolean hasTrackedInteractionWorker(String interactionID) {
        String id = interactionID == null ? "" : interactionID.trim();
        synchronized (INTERACTION_LIFECYCLE_LOCK) {
            return !id.isEmpty() && INTERACTION_WORKERS.containsKey(id);
        }
    }

    static boolean awaitInteractionWorkerStopped(
            String interactionID,
            long timeoutMilliseconds
    ) {
        String id = interactionID == null ? "" : interactionID.trim();
        InteractionWorkerExit exit = INTERACTION_EXITS.get(id);
        if (exit == null) return true;
        boolean stopped = exit.await(Math.max(0L, timeoutMilliseconds));
        if (stopped) INTERACTION_EXITS.remove(id, exit);
        return stopped;
    }

    static boolean releaseTerminalInteraction(
            Context context,
            String interactionID
    ) {
        String id = interactionID == null ? "" : interactionID.trim();
        if (id.isEmpty() || !BridgeInteractionRegistry.terminal(id)) {
            return false;
        }
        boolean released;
        synchronized (INTERACTION_LIFECYCLE_LOCK) {
            released = releaseInteractionResourcesLocked(context, id);
        }
        // Completed workers leave immediately. Remove their exit tracker here;
        // cancelled-but-still-running workers remain observable by /cancel.
        awaitInteractionWorkerStopped(id, 0L);
        return released;
    }

    private static boolean releaseInteractionResourcesLocked(
            Context context,
            String interactionID
    ) {
        String id = interactionID == null ? "" : interactionID.trim();
        if (id.isEmpty()) return false;
        BridgeConfigurationProxy.release(id);
        boolean workerReleased = cancelInteractionWorkerLocked(id);
        boolean uiReleased = false;
        try {
            uiReleased = BridgeActivity.releaseTerminalUI(context, id);
        } catch (Throwable error) {
            Log.w(
                    TAG,
                    "Unable to release terminal interaction="
                            + shortHash(id)
                            + " error="
                            + error.getClass().getSimpleName()
            );
        }
        BridgeProviderOwnerRegistry.releaseInteraction(id);
        return workerReleased || uiReleased;
    }

    private static boolean cancelInteractionWorkerLocked(String id) {
        Future<?> worker = INTERACTION_WORKERS.remove(id);
        if (worker == null) return false;
        if (worker.isDone()) return true;
        boolean cancelled = worker.cancel(true) || worker.isCancelled();
        InteractionWorkerExit exit = INTERACTION_EXITS.get(id);
        if (cancelled && exit != null) exit.cancelBeforeStart();
        return cancelled;
    }

    /** Tracks the real callable lifetime, not merely Future cancellation. */
    private static final class InteractionWorkerExit {
        private static final int QUEUED = 0;
        private static final int STARTED = 1;
        private static final int CANCELLED_BEFORE_START = 2;
        private static final int FINISHED = 3;
        private final AtomicInteger lifecycle = new AtomicInteger(QUEUED);
        private final CountDownLatch finished = new CountDownLatch(1);

        boolean begin() {
            return lifecycle.compareAndSet(QUEUED, STARTED);
        }

        void finish() {
            if (lifecycle.getAndSet(FINISHED) != FINISHED) {
                finished.countDown();
            }
        }

        void cancelBeforeStart() {
            if (lifecycle.compareAndSet(QUEUED, CANCELLED_BEFORE_START)) {
                finished.countDown();
            }
        }

        boolean await(long timeoutMilliseconds) {
            try {
                return timeoutMilliseconds == 0L
                        ? finished.getCount() == 0L
                        : finished.await(timeoutMilliseconds, TimeUnit.MILLISECONDS);
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                return false;
            }
        }
    }

    private static <T> T runProvider(ThrowingSupplier<T> operation)
            throws Exception {
        return await(PROVIDER_WORKERS.submit(operation::get));
    }

    private static void runMedia(ThrowingAction operation) throws Exception {
        await(MEDIA_WORKERS.submit(() -> {
            operation.run();
            return null;
        }));
    }

    private static void writeTimeshift(Context context, Socket client, BufferedInputStream input,
            BufferedOutputStream output, String id, Map<String, String> query) throws Exception {
        if (id.isEmpty() || id.contains("/") || query.size() != 1 || !query.containsKey("time")) {
            writeJSON(output, 400, failure("Invalid timeshift request"));
            return;
        }
        if (BridgeTimeshiftSessionRegistry.get(id) == null) {
            writeJSON(output, 410, failure("Timeshift session expired"));
            return;
        }
        BridgeTimeshiftSessionRegistry.Operation operation;
        try { operation = BridgeTimeshiftSessionRegistry.begin(id, query.get("time")); }
        catch (IOException invalid) { writeJSON(output, 400, failure("Invalid timeshift request")); return; }
        Future<JSONObject> pending = MEDIA_WORKERS.submit(() -> DexSpiderRegistry.get(context).timeshift(operation));
        int previousTimeout = client.getSoTimeout();
        try {
            client.setSoTimeout(100);
            while (true) {
                if (System.nanoTime() >= operation.deadline) {
                    writeJSON(output, 504, failure("Timeshift endpoint timed out"));
                    return;
                }
                try {
                    JSONObject result = pending.get(100, TimeUnit.MILLISECONDS);
                    operation.requireCurrent();
                    writeJSON(output, 200, result);
                    return;
                } catch (java.util.concurrent.TimeoutException waiting) {
                    // This route has no request body or pipelining. Observe EOF
                    // so cancelling a Mac seek also cancels the Android HTTP
                    // request, including one stalled before response headers.
                    try {
                        if (input.read() == -1) return;
                        writeJSON(output, 400, failure("Unexpected timeshift request body"));
                        return;
                    } catch (java.net.SocketTimeoutException stillConnected) { }
                } catch (ExecutionException | IOException failed) {
                    writeJSON(output, 502, failure("Timeshift request failed or was superseded"));
                    return;
                }
            }
        } finally {
            operation.cancel();
            pending.cancel(true);
            operation.close();
            client.setSoTimeout(previousTimeout);
        }
    }

    private static <T> T await(Future<T> future) throws Exception {
        try {
            return future.get();
        } catch (InterruptedException error) {
            future.cancel(true);
            Thread.currentThread().interrupt();
            throw error;
        } catch (ExecutionException error) {
            Throwable cause = error.getCause();
            if (cause instanceof Exception) throw (Exception) cause;
            if (cause instanceof Error) throw (Error) cause;
            throw new IOException("Worker failed");
        }
    }

    @FunctionalInterface
    private interface ThrowingSupplier<T> {
        T get() throws Exception;
    }

    @FunctionalInterface
    private interface ThrowingAction {
        void run() throws Exception;
    }

    static String requestPath(String target) {
        int marker = target.indexOf('?');
        return marker < 0 ? target : target.substring(0, marker);
    }

    private static String interactionID(String path, String suffix) {
        String prefix = "/v1/interactions/";
        if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
        String id = path.substring(prefix.length(), path.length() - suffix.length());
        if (id.isEmpty() || id.indexOf('/') >= 0) return null;
        try {
            return URLDecoder.decode(id, "UTF-8");
        } catch (Throwable ignored) {
            return id;
        }
    }

    static Map<String, String> parseQuery(String target) {
        Map<String, String> values = new LinkedHashMap<>();
        int marker = target.indexOf('?');
        if (marker < 0 || marker + 1 >= target.length()) return values;
        String query = target.substring(marker + 1);
        for (String item : query.split("&")) {
            if (item.isEmpty()) continue;
            int separator = item.indexOf('=');
            String key = separator < 0 ? item : item.substring(0, separator);
            String value = separator < 0 ? "" : item.substring(separator + 1);
            try {
                values.put(
                        URLDecoder.decode(key, "UTF-8"),
                        URLDecoder.decode(value, "UTF-8")
                );
            } catch (Throwable ignored) {
                values.put(key, value);
            }
        }
        return values;
    }

    private static long eventSequenceAfter(String target) {
        String raw = parseQuery(target).get("after");
        if (raw == null || raw.trim().isEmpty()) return 0L;
        try {
            return Math.max(0L, Long.parseLong(raw.trim()));
        } catch (NumberFormatException ignored) {
            return 0L;
        }
    }

    static Map<String, String> readHeaders(BufferedInputStream input)
            throws IOException {
        Map<String, String> headers = new HashMap<>();
        while (true) {
            String line = readLine(input);
            if (line.isEmpty()) return headers;
            int separator = line.indexOf(':');
            if (separator <= 0) continue;
            headers.put(
                    line.substring(0, separator).trim().toLowerCase(Locale.ROOT),
                    line.substring(separator + 1).trim()
            );
        }
    }

    static String readLine(BufferedInputStream input) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        int previous = -1;
        while (bytes.size() < 8_192) {
            int value = input.read();
            if (value == -1) throw new EOFException();
            if (previous == '\r' && value == '\n') {
                byte[] line = bytes.toByteArray();
                return new String(line, 0, Math.max(0, line.length - 1),
                        StandardCharsets.US_ASCII);
            }
            bytes.write(value);
            previous = value;
        }
        throw new IOException("Header line is too long");
    }

    static byte[] readExactly(BufferedInputStream input, int count)
            throws IOException {
        byte[] value = new byte[count];
        int offset = 0;
        while (offset < count) {
            int read = input.read(value, offset, count - offset);
            if (read < 0) throw new EOFException();
            offset += read;
        }
        return value;
    }

    static int parseLength(String value) {
        try {
            return value == null ? 0 : Integer.parseInt(value);
        } catch (NumberFormatException error) {
            return -1;
        }
    }

    static JSONObject failure(String message) {
        JSONObject value = new JSONObject();
        try {
            value.put("ok", false);
            value.put("error", message);
        } catch (Throwable ignored) {
        }
        return value;
    }

    private static JSONObject withProviderOwner(
            JSONObject state,
            String interactionID
    ) {
        JSONObject output = state == null ? new JSONObject() : state;
        JSONObject owner = BridgeProviderOwnerRegistry.state(interactionID);
        if (owner == null) return output;
        try {
            java.util.Iterator<String> keys = owner.keys();
            while (keys.hasNext()) {
                String key = keys.next();
                output.put(key, owner.opt(key));
            }
        } catch (Throwable ignored) {
        }
        return output;
    }

    private static String safeMessage(Throwable error) {
        return BridgeInvocationFailure.message(error);
    }

    private static void writeSessionMedia(
            Context context, Socket client, BufferedInputStream input,
            BufferedOutputStream output, String sessionID,
            Map<String, String> clientHeaders, Map<String, String> query,
            boolean headersOnly
    ) throws IOException {
        BridgeMediaSessionRegistry.Session session = BridgeMediaSessionRegistry.get(sessionID.split("/(?:dash|hls)/", 2)[0]);
        // Legacy clients may half-close their write side before reading the
        // response. Monitor only capabilities explicitly prepared by our mpv
        // host. Provider streams are now owned by the same request lifetime.
        boolean watch = session != null && session.cancelOnDisconnect && (!headersOnly || isSeekVerification(clientHeaders))
                && !clientHeaders.containsKey("transfer-encoding")
                && parseLength(clientHeaders.get("content-length")) == 0;
        try (MediaRequestLifetime lifetime = new MediaRequestLifetime(client, input, watch)) {
            writeSessionMediaOwned(context, output, sessionID, clientHeaders, query, headersOnly, lifetime);
        }
    }

    private static boolean isSeekVerification(Map<String, String> headers) {
        return "verify-v1".equals(headers.get("x-okvideomac-range-proof"));
    }

    static final class SeekProof {
        final SizedIsoMedia media;
        final int status;

        private SeekProof(SizedIsoMedia media, int status) {
            this.media = media;
            this.status = status;
        }

        static SeekProof verify(BridgeMediaSessionRegistry.Session session, String sessionFingerprint,
                MediaRequestLifetime lifetime, PrefixedIsoMedia.Source proxySource,
                java.util.function.Consumer<String> diagnostic) {
            synchronized (session.prefixedIsoLock) {
                final SizedIsoMedia.PendingProof pending;
                synchronized (session) {
                    if (lifetime.isDisconnected() || !session.isCurrent() || !sessionFingerprint.equals(session.upstreamFingerprint)) {
                        return new SeekProof(null, 410);
                    }
                    if (session.sizedIso != null) return new SeekProof(session.sizedIso, 206);
                    pending = session.pendingIsoProof;
                    if (pending == null) return new SeekProof(null, 409);
                }
                SizedIsoMedia confirmed = null;
                boolean temporary = false;
                try {
                    confirmed = pending.verify(proxySource, diagnostic);
                } catch (Exception failure) {
                    temporary = SizedIsoMedia.canRetryProof(failure);
                    diagnostic.accept("reason=" + BridgeProxyFailure.diagnostic(failure));
                }
                // Keep the saved prefix until the same connection commits its
                // result. Disconnect and commit share the lifetime monitor.
                synchronized (session) {
                    synchronized (lifetime) {
                        if (!lifetime.isDisconnected() && session.isCurrent() && session.pendingIsoProof == pending
                                && sessionFingerprint.equals(session.upstreamFingerprint)) {
                            session.sizedIso = confirmed;
                            if (!temporary) session.pendingIsoProof = null;
                            return new SeekProof(confirmed, confirmed != null ? 206 : temporary ? 503 : 409);
                        }
                    }
                }
                if (confirmed != null) confirmed.releaseCache();
                return new SeekProof(null, 410);
            }
        }
    }

    private static void writeSessionMediaOwned(
            Context context,
            BufferedOutputStream output,
            String sessionID,
            Map<String, String> clientHeaders,
            Map<String, String> query,
            boolean headersOnly, MediaRequestLifetime lifetime
    ) throws IOException {
        String[] resourcePath = sessionID.split("/(?:dash|hls)/", 2);
        boolean dashChild = resourcePath.length == 2 && sessionID.contains("/dash/");
        boolean hlsChild = resourcePath.length == 2 && sessionID.contains("/hls/");
        BridgeMediaSessionRegistry.Session session =
                BridgeMediaSessionRegistry.get(resourcePath[0]);
        if (session == null) {
            writeJSON(output, 410, failure("Media session expired or missing"));
            return;
        }
        final long failureOwner = session.failures.begin(sessionID);
        java.util.List<String> upstreamURLs;
        try {
            upstreamURLs = dashChild ? session.resolveDashResource(resourcePath[1], query) : java.util.Collections.singletonList(hlsChild ? session.resolveHLSResource(resourcePath[1], query) : session.upstreamURL);
        } catch (IOException error) {
            session.failures.record(sessionID, failureOwner, "session_expired", 410, lifetime.isDisconnected());
            writeJSON(output, 410, failure("DASH media context expired or invalid"));
            return;
        }
        String upstreamURL = upstreamURLs.get(0);
        boolean resumeDASH = dashChild && session.staticDASH;
        MediaRequestNetworkPolicy networkPolicy = session.networkPolicy;
        String requestID = UUID.randomUUID().toString().substring(0, 8);
        LinkedHashMap<String, String> forwarded = new LinkedHashMap<>();

        // Ordinary player preferences may be inherited from the client, but
        // provider authorization remains authoritative and never leaves this
        // process. Range is intentionally client-owned for seeking.
        for (String name : FORWARDED_MEDIA_REQUEST_HEADERS) {
            String value = clientHeaders.get(name);
            if (value != null && !value.trim().isEmpty()) {
                forwarded.put(name, value);
            }
        }
        final Map<String, String> sessionHeaders;
        final String sessionFingerprint;
        synchronized (session) {
            sessionHeaders = session.headerSnapshot();
            sessionFingerprint = session.upstreamFingerprint;
        }
        for (Map.Entry<String, String> entry : sessionHeaders.entrySet()) {
            putHeaderIgnoreCase(
                    forwarded,
                    entry.getKey(),
                    entry.getValue()
            );
        }
        if (hlsChild && !sameOrigin(requireSessionMediaURI(session.upstreamURL), requireSessionMediaURI(upstreamURL))) {
            stripCrossOriginProviderHeaders(forwarded);
        }
        String range = clientHeaders.get("range");
        if (range != null && !range.trim().isEmpty()) {
            putHeaderIgnoreCase(forwarded, "Range", range);
        }
        URI providerProxy = providerProxyURI(upstreamURL);
        boolean seekVerification = isSeekVerification(clientHeaders);
        if (seekVerification && (!headersOnly || !"bytes=0-0".equals(range)
                || providerProxy == null || hlsChild || dashChild)) {
            writeBytes(output, 409, "text/plain", new byte[0]);
            return;
        }
        if (BuildConfig.MEDIA_RANGE_AUDIT && "1".equals(clientHeaders.get("x-okvideomac-range-audit"))) {
            writeJSON(output, 200, MediaRangeAudit.run(session, forwarded, providerProxy == null));
            return;
        }
        if (!dashChild && !hlsChild && session.aliOriginalFileCompatibility && session.owner != null
                && LocalCloudFileReader.supports(requireSessionMediaURI(upstreamURL))) {
            lifetime.checkConnected();
            final LocalCloudFileReader.Opened opened;
            try {
                opened = session.localFileReader(forwarded).open(range);
            } catch (LocalCloudFileReader.Unsatisfiable invalid) {
                writeBytes(output, 416, "text/plain", new byte[0]);
                return;
            }
            Map<String, String> responseHeaders = new LinkedHashMap<>();
            responseHeaders.put("Accept-Ranges", "bytes");
            responseHeaders.put("Content-Range", "bytes " + opened.start + "-" + opened.end + "/" + opened.total);
            Log.i(TAG, "LocalFileRange request=" + requestID + " session=" + shortHash(session.id)
                    + " range=" + safeByteMetadata(range) + " blockBytes=" + LocalCloudFileReader.BLOCK_BYTES);
            MEDIA_READ_REQUEST.set(requestID);
            try {
                writeProxy(output, new Object[]{range == null ? 200 : 206, opened.mime,
                        session.guardStream(opened.body), responseHeaders}, headersOnly);
            } finally { MEDIA_READ_REQUEST.remove(); }
            return;
        }
        if (providerProxy != null) {
            if (session.owner == null) {
                writeJSON(
                        output,
                        409,
                        failure("Media session has no provider owner")
                );
                return;
            }
            Map<String, String> params = parseQuery(
                    providerProxy.getRawPath()
                            + (providerProxy.getRawQuery() == null
                            ? ""
                            : "?" + providerProxy.getRawQuery())
            );
            // NanoHTTPD exposes request-header keys in lower case. Preserve
            // that CatVod contract when a secure 9978 session calls the exact
            // Spider proxy directly after its short playerContent lease ends.
            for (Map.Entry<String, String> entry : forwarded.entrySet()) {
                params.put(
                        entry.getKey().toLowerCase(Locale.ROOT),
                        entry.getValue()
                );
            }
            Log.i(TAG, "MediaProxyContext request=" + requestID + " session=" + shortHash(session.id)
                    + " cookie=" + params.containsKey("cookie") + " referer=" + params.containsKey("referer")
                    + " userAgent=" + params.containsKey("user-agent") + " range=" + params.containsKey("range"));
            Object[] response = null;
            long proxyStarted = System.nanoTime();
            boolean continuousReader = "continuous-v1".equals(clientHeaders.get("x-okvideomac-byte-source"));
            boolean sequentialStart = continuousReader && !headersOnly && "bytes=0-".equals(range)
                    && "on-demand-v1".equals(clientHeaders.get("x-okvideomac-range-proof"));
            // Shared verified byte windows own only immutable session context.
            // A downstream reader can detach without canceling another reader.
            PrefixedIsoMedia.Source windowSource = requested -> {
                if (!session.isCurrent() || !sessionFingerprint.equals(session.upstreamFingerprint))
                    throw new IOException("Media context changed");
                Map<String, String> scoped = new LinkedHashMap<>(params);
                if (requested == null) scoped.remove("range"); else scoped.put("range", requested);
                Object[] value = DexSpiderRegistry.get(context).proxy(session.owner, scoped);
                if (validProxyResponse(value)) {
                    value = value.clone(); value[2] = session.guardStream((InputStream)value[2]);
                }
                return value;
            };
            PrefixedIsoMedia.Source proxySource = requested -> {
                lifetime.checkConnected();
                if (!session.isCurrent() || !sessionFingerprint.equals(session.upstreamFingerprint))
                    throw new IOException("Media context changed");
                Map<String, String> scoped = new LinkedHashMap<>(params);
                if (requested == null) scoped.remove("range"); else scoped.put("range", requested);
                Object[] value;
                try (MediaRequestLifetime.ProviderCall call = lifetime.beginProviderCall()) {
                    value = DexSpiderRegistry.get(context).proxy(session.owner, scoped);
                }
                Log.i(TAG, "MediaProxySource request=" + requestID
                        + " status=" + (validProxyResponse(value) ? value[0] : 0)
                        + " contentRange=" + safeByteMetadata(value == null ? null : PrefixedIsoMedia.header(value, "Content-Range"))
                        + " identity=" + (value != null && PrefixedIsoMedia.identityEncoding(value)));
                if (validProxyResponse(value)) {
                    value = value.clone(); value[2] = lifetime.track(session.guardStream((InputStream)value[2]));
                }
                return value;
            };
            if (seekVerification) {
                SeekProof result = SeekProof.verify(session, sessionFingerprint, lifetime, proxySource,
                        stage -> Log.i(TAG, "IsoSeekVerification request=" + requestID + " " + stage));
                if (lifetime.isDisconnected()) return;
                if (result.media == null) {
                    writeBytes(output, result.status, "text/plain", new byte[0]);
                } else {
                    try { writeProxy(output, result.media.open(range, proxySource, true), true); }
                    catch (Exception error) { throw new IOException("Could not serve verified media length", error); }
                }
                return;
            }
            try {
                PrefixedIsoMedia verified;
                SizedMatroskaMedia matroska;
                SizedIsoMedia iso;
                synchronized (session) { verified = session.prefixedIso; matroska = session.sizedMatroska; iso = session.sizedIso; }
                if (verified != null) {
                    response = verified.open(range, proxySource, headersOnly);
                } else if (iso != null) {
                    response = iso.open(range, continuousReader ? proxySource : windowSource, headersOnly, continuousReader);
                } else if (matroska != null) {
                    response = matroska.open(range, proxySource, headersOnly);
                } else {
                    Future<Object[]> opening = PROVIDER_WORKERS.submit(() -> proxySource.open(range));
                    lifetime.attach(() -> opening.cancel(true));
                    response = await(opening);
                    if (!headersOnly && range != null && MediaProbeBudget.reportsEmptyPlaybackAddress(response)) {
                        // Resolving a plugin stream can have side effects. An explicit
                        // player retry can obtain a fresh capability for this episode.
                        throw new MediaProbeBudget.ResponseFailure(200, "empty_playback_address", false);
                    }
                    Log.i(TAG, "MediaProxyTiming request=" + requestID + " stage=first_response elapsedMs="
                            + (System.nanoTime() - proxyStarted) / 1_000_000);
                    long[] requested = VirtualMediaRange.requestedRange(range);
                    if (!headersOnly && (range == null || requested != null && requested[0] == 0)) {
                        synchronized (session.prefixedIsoLock) {
                            boolean inspect;
                            synchronized (session) {
                                verified = session.prefixedIso;
                                matroska = session.sizedMatroska;
                                iso = session.sizedIso;
                                // A failed upstream read says nothing about the container.
                                // Leave the probe available when a later media GET succeeds.
                                inspect = !session.prefixedIsoProbeAttempted && validProxyResponse(response)
                                        && (Integer) response[0] >= 200 && (Integer) response[0] < 300
                                        && !MediaProbeBudget.nonMedia(response);
                            }
                            if (inspect) {
                                SizedIsoMedia.PendingProof[] deferred = new SizedIsoMedia.PendingProof[1];
                                verified = PrefixedIsoMedia.inspect(response, proxySource, proxyStarted);
                                if (verified == null) matroska = SizedMatroskaMedia.inspect(response, proxySource, proxyStarted,
                                        stage -> Log.i(TAG, "MatroskaProof request=" + requestID + " " + stage));
                                if (verified == null && matroska == null) iso = SizedIsoMedia.inspect(response, proxySource, proxyStarted,
                                        stage -> Log.i(TAG, "IsoProof request=" + requestID + " " + stage),
                                        pending -> deferred[0] = pending, sequentialStart);
                                synchronized (session) {
                                    if (!session.isCurrent() || !sessionFingerprint.equals(session.upstreamFingerprint)) {
                                        if (validProxyResponse(response)) ((InputStream)response[2]).close();
                                        throw new IOException("Media context changed");
                                    }
                                    session.pendingIsoProof = deferred[0];
                                    session.prefixedIso = verified;
                                    session.sizedMatroska = matroska;
                                    session.sizedIso = iso;
                                    session.prefixedIsoProbeAttempted = true;
                                }
                            }
                            if (verified != null) {
                                if (validProxyResponse(response)) ((InputStream)response[2]).close();
                                response = verified.open(range, proxySource, false);
                                Log.i(TAG, "MediaContainerProof request=" + requestID + " prefix=" + verified.prefix
                                        + " length=" + verified.length + " ranges=verified eof=verified");
                            } else if (iso != null) {
                                response = iso.decorate(response, range);
                                Log.i(TAG, "MediaContainerProof request=" + requestID + " container=iso"
                                        + " length=" + iso.length + " cachedBytes=" + iso.cachedBytes
                                        + " ranges=verified eof=verified");
                            } else if (matroska != null) {
                                // Proof restored every sniffed byte. Keep this valid
                                // response instead of asking the provider to reopen it.
                                response = matroska.decorate(response, range);
                                Log.i(TAG, "MediaContainerProof request=" + requestID + " container=matroska"
                                        + " length=" + matroska.length + " ranges=verified eof=verified");
                            }
                        }
                    }
                }
            } catch (Exception error) {
                if (validProxyResponse(response)) try { ((InputStream)response[2]).close(); } catch (IOException ignored) { }
                if (error instanceof MediaProbeBudget.ResponseFailure) {
                    MediaProbeBudget.ResponseFailure failure = (MediaProbeBudget.ResponseFailure) error;
                    boolean httpError = failure.status >= 400 && failure.status <= 599;
                    session.failures.record(sessionID, failureOwner, httpError ? "http" : failure.reason,
                            failure.status, lifetime.isDisconnected());
                    writeBytes(output, httpError ? failure.status : 502, "text/plain", new byte[0], failure.terminalReason());
                    return;
                }
                String kind = MediaFailureState.transport(error);
                if (kind == null) kind = "plugin";
                session.failures.record(sessionID, failureOwner, kind, 0, lifetime.isDisconnected());
                Log.w(TAG, "MediaProxyFailure request=" + requestID + " session=" + shortHash(session.id)
                        + " diagnostic=" + BridgeProxyFailure.diagnostic(error));
                writeMediaFailure(output, kind, "Spider internal proxy failed");
                return;
            }
            if (!validProxyResponse(response)) {
                session.failures.record(sessionID, failureOwner, "plugin", 0, lifetime.isDisconnected());
                Log.w(TAG, "MediaProxyFailure request=" + requestID + " session=" + shortHash(session.id)
                        + " diagnostic=invalidResponse");
                writeMediaFailure(output, "plugin", "Spider internal proxy failed");
                return;
            }
            session.failures.record(sessionID, failureOwner, (Integer)response[0] >= 400 ? "http" : null,
                    (Integer)response[0], lifetime.isDisconnected());
            response = response.clone();
            response[2] = lifetime.track(session.guardStream((InputStream) response[2]));
            if (!headersOnly && (Integer) response[0] == 206 && !completeManifestResponse(206, PrefixedIsoMedia.header(response, "Content-Range"))
                    && DashManifest.isDASH((String) response[1])) {
                ((InputStream) response[2]).close();
                session.failures.record(sessionID, failureOwner, "unsupported", 0, lifetime.isDisconnected());
                writeMediaFailure(output, "unsupported", "Plugin returned an incomplete playlist");
                return;
            }
            if (!headersOnly && completeManifestResponse((Integer) response[0], PrefixedIsoMedia.header(response, "Content-Range")) && DashManifest.isDASH((String) response[1])) {
                byte[] manifest = DashManifest.rewrite((InputStream) response[2], upstreamURL,
                        url -> session.registerDashResource(url, sessionFingerprint), value -> session.staticDASH = value);
                // Rewritten bytes have new framing; upstream byte ranges and
                // Content-Length no longer describe the downstream manifest.
                response = new Object[]{200, "application/dash+xml", session.guardStream(new java.io.ByteArrayInputStream(manifest))};
            }
            if (!headersOnly && ((Integer) response[0] == 200 || (Integer) response[0] == 206) && networkPolicy.source != null) {
                HLSManifest.Probe probe = HLSManifest.probe((InputStream) response[2], (String) response[1], upstreamURL);
                response[2] = probe.stream;
                if (probe.hls) {
                    if (!completeManifestResponse((Integer) response[0], PrefixedIsoMedia.header(response, "Content-Range"))) {
                        probe.stream.close();
                        session.failures.record(sessionID, failureOwner, "unsupported", 0, lifetime.isDisconnected());
                        writeMediaFailure(output, "unsupported", "Plugin returned an incomplete playlist");
                        return;
                    }
                    byte[] manifest = HLSManifest.rewrite(probe.stream, upstreamURL,
                        hlsChild ? session.hlsVariables(resourcePath[1]) : java.util.Collections.emptyMap(),
                        (url, variables) -> session.registerHLSResource(url, variables, sessionFingerprint));
                    response = new Object[]{200, "application/vnd.apple.mpegurl", session.guardStream(new java.io.ByteArrayInputStream(manifest))};
                }
            }
            Log.i(TAG, "MediaProxyReady request=" + requestID + " session=" + shortHash(session.id)
                    + " setupMs=" + (System.nanoTime() - proxyStarted) / 1_000_000
                    + " status=" + response[0] + " clientRange=" + safeByteMetadata(range)
                    + " contentRange=" + safeByteMetadata(PrefixedIsoMedia.header(response, "Content-Range")));
            if (continuousReader) {
                synchronized (session) {
                    String state = null;
                    if (session.pendingIsoProof != null && sessionFingerprint.equals(session.upstreamFingerprint)
                            && Integer.valueOf(206).equals(response[0]) && !MediaProbeBudget.nonMedia(response)
                            && PrefixedIsoMedia.header(response, "Content-Range") == null) {
                        state = sequentialStart && session.pendingIsoProof.hasSequentialStart ? "sequential-v1" : "pending-v1";
                    }
                    response = ProxyResponse.withRangeProofState(response, state);
                }
            }
            MEDIA_READ_REQUEST.set(requestID);
            try { writeProxy(output, response, headersOnly); }
            catch (IOException error) {
                String kind = MediaFailureState.transport(error);
                if (kind != null) session.failures.record(sessionID, failureOwner, kind, 0, lifetime.isDisconnected());
                if (!lifetime.isDisconnected()) Log.w(TAG, "MediaReadFailure request=" + requestID
                        + " diagnostic=" + BridgeProxyFailure.diagnostic(error));
                throw error;
            } finally { MEDIA_READ_REQUEST.remove(); }
            return;
        }
        synchronized (session) {
            if (!sessionFingerprint.equals(session.upstreamFingerprint)) throw new IOException("Media context changed");
            if (!dashChild && !hlsChild && session.virtualRange != null && range != null) {
                putHeaderIgnoreCase(forwarded, "Range", session.virtualRange.upstreamRange(range));
            }
        }
        final SessionMediaResponse mediaResponse;
        try {
            SessionMediaResponse selected = null;
            IOException lastFailure = null;
            for (String candidate : upstreamURLs) {
                lifetime.checkConnected();
                try {
                    selected = executeSessionMedia(requireSessionMediaURI(candidate), forwarded, headersOnly, networkPolicy, lifetime, resumeDASH);
                    int status = selected.response.code();
                    // libmpv also sends Range for manifests. A complete 206 is
                    // a whole document, but a partial document must be fetched
                    // without Range before any relative URI is exposed.
                    if (!headersOnly && status == 206
                            && (DashManifest.isDASH(selected.response.header("Content-Type"))
                                || (networkPolicy.source != null && isHLSResponse(selected.response, selected.upstream.toString())))
                            && !completeManifestResponse(status, selected.response.header("Content-Range"))) {
                        selected.response.close(); selected = null;
                        Map<String, String> documentHeaders = new LinkedHashMap<>(forwarded);
                        documentHeaders.keySet().removeIf(key -> key.equalsIgnoreCase("Range") || key.equalsIgnoreCase("If-Range"));
                        selected = executeSessionMedia(requireSessionMediaURI(candidate), documentHeaders, false, networkPolicy, lifetime, false);
                        status = selected.response.code();
                        if (status == 206 && !completeManifestResponse(status, selected.response.header("Content-Range"))) {
                            selected.response.close(); selected = null;
                            throw new IOException("Upstream returned an incomplete playlist");
                        }
                    }
                    if (dashChild && status == 403) {
                        Map<String, String> compatibility = DashManifest.forbiddenCDNHeaders(candidate, forwarded, sessionHeaders);
                        if (compatibility != null) {
                            selected.response.close();
                            selected = null;
                            selected = executeSessionMedia(requireSessionMediaURI(candidate), compatibility, headersOnly, networkPolicy, lifetime, resumeDASH);
                            status = selected.response.code();
                        }
                    }
                    if (status >= 200 && status < 300) {
                        if (dashChild) session.preferDashResource(resourcePath[1], candidate, query);
                        break;
                    }
                    if (candidate.equals(upstreamURLs.get(upstreamURLs.size() - 1))) break;
                    selected.response.close();
                    selected = null;
                } catch (IOException error) { lastFailure = error; }
            }
            if (selected == null) throw lastFailure == null ? new IOException("No DASH media mirror available") : lastFailure;
            mediaResponse = selected;
        } catch (IOException | IllegalArgumentException error) {
            String kind = MediaFailureState.transport(error);
            if (kind == null) kind = "unsupported";
            session.failures.record(sessionID, failureOwner, kind, 0, lifetime.isDisconnected());
            Log.w(
                    TAG,
                    "Media session request=" + requestID
                            + " session=" + shortHash(session.id)
                            + " status=transport_error"
                            + " error=" + error.getClass().getSimpleName()
                            + " method=" + (headersOnly ? "HEAD" : "GET")
                            + " range=" + hasHeaderIgnoreCase(forwarded, "range")
                            + " headers=" + redactedHeaderNames(forwarded)
            );
            writeMediaFailure(output, kind, "Upstream media request failed");
            return;
        }
        try (Response response = mediaResponse.response) {
            session.failures.record(sessionID, failureOwner, response.code() >= 400 ? "http" : null,
                    response.code(), lifetime.isDisconnected());
            if (!headersOnly && completeManifestResponse(response.code(), response.header("Content-Range")) && DashManifest.isDASH(response.header("Content-Type")) && response.body() != null) {
                byte[] manifest = DashManifest.rewrite(session.guardStream(response.body().byteStream()),
                        mediaResponse.upstream.toString(), url -> session.registerDashResource(url, sessionFingerprint), value -> session.staticDASH = value);
                writeProxy(output, new Object[]{200, "application/dash+xml", session.guardStream(new java.io.ByteArrayInputStream(manifest))}, false);
                return;
            }
            if (!headersOnly && completeManifestResponse(response.code(), response.header("Content-Range")) && networkPolicy.source != null
                    && isHLSResponse(response, mediaResponse.upstream.toString())) {
                byte[] manifest = HLSManifest.rewrite(session.guardStream(response.body().byteStream()), mediaResponse.upstream.toString(),
                    hlsChild ? session.hlsVariables(resourcePath[1]) : java.util.Collections.emptyMap(),
                    (url, variables) -> session.registerHLSResource(url, variables, sessionFingerprint));
                writeProxy(output, new Object[]{200, "application/vnd.apple.mpegurl", session.guardStream(new java.io.ByteArrayInputStream(manifest))}, false);
                return;
            }
            String normalizedRange = null;
            boolean changedRange = false;
            synchronized (session) {
                if (!sessionFingerprint.equals(session.upstreamFingerprint)
                        || BridgeMediaSessionRegistry.get(session.id) != session) throw new IOException("Media context changed");
                if (!dashChild && !hlsChild && !headersOnly && !session.virtualRangeProbeAttempted
                        && VirtualMediaRange.candidate(response, range)) {
                    session.virtualRangeProbeAttempted = true;
                    session.virtualRange = VirtualMediaRange.probe(response, mediaResponse.headers, networkPolicy);
                    if (BridgeMediaSessionRegistry.get(session.id) != session) throw new IOException("Media session expired during proof");
                    Log.i(TAG, "MediaRangeProof session=" + shortHash(session.id)
                            + " outcome=" + (session.virtualRange == null ? "unproven" : "verified"));
                }
                if (!dashChild && !hlsChild && session.virtualRange != null && range != null && response.code() == 206) {
                    try { normalizedRange = session.virtualRange.downstreamRange(range, response.header("Content-Range")); }
                    catch (IOException invalid) { changedRange = true; }
                } else if (response.code() == 206) {
                    long[] requested = VirtualMediaRange.requestedRange(range);
                    long[] returned = VirtualMediaRange.contentRange(response.header("Content-Range"));
                    changedRange = requested != null && returned != null && requested[0] != returned[0];
                }
            }
            if (changedRange) {
                session.failures.record(sessionID, failureOwner, "invalid_range_response", response.code(), lifetime.isDisconnected());
                writeMediaFailure(output, "invalid_range_response", "Upstream media range changed");
                return;
            }
            Log.i(
                    TAG,
                    "Media session request=" + requestID
                            + " session=" + shortHash(session.id)
                            + " hostHash=" + shortHash(
                                    mediaResponse.upstream.getHost()
                                            .toLowerCase(Locale.ROOT)
                            )
                            + " status=" + response.code()
                            + " redirects=" + mediaResponse.redirects
                            + " method=" + (headersOnly ? "HEAD" : "GET")
                            + " range=" + hasHeaderIgnoreCase(
                                    mediaResponse.headers,
                                    "range"
                            )
                            + " headers=" + redactedHeaderNames(
                                    mediaResponse.headers
                            )
            );
            // Ordinary provider streams retain their upstream EOF boundary.
            // Only recognized static DASH representations use the
            // bounded, identity-checked continuation below.
            try {
                Log.i(TAG, "MediaRead request=" + requestID
                        + " session=" + shortHash(session.id)
                        + " clientRange=" + safeByteMetadata(range)
                        + " forwardedRange=" + safeByteMetadata(response.request().header("Range"))
                        + " status=" + response.code()
                        + " contentRange=" + safeByteMetadata(response.header("Content-Range"))
                        + " contentLength=" + safeByteMetadata(response.header("Content-Length"))
                        + " bodyLength=" + (response.body() == null ? -1 : response.body().contentLength())
                        + " outputRange=" + safeByteMetadata(normalizedRange == null ? response.header("Content-Range") : normalizedRange)
                        + " outputFraming=chunked");
                MEDIA_READ_REQUEST.set(requestID);
                try {
                    if (resumeDASH && !headersOnly && response.code() == 206) {
                        writeResumableDASH(output, mediaResponse, session, sessionFingerprint,
                                upstreamURLs, range, networkPolicy, lifetime, requestID);
                    } else {
                        writeMediaResponse(output, response, headersOnly, normalizedRange, session);
                    }
                } finally {
                    MEDIA_READ_REQUEST.remove();
                }
            } catch (IOException error) {
                // Closing the response eventually releases the body, but an
                // explicit cancel stops the upstream transfer immediately
                // when mpv abandons an old Range request during seeking.
                String kind = MediaFailureState.transport(error);
                if (kind != null && !mediaResponse.call.isCanceled())
                    session.failures.record(sessionID, failureOwner, kind, 0, lifetime.isDisconnected());
                mediaResponse.call.cancel();
                throw error;
            }
        }
    }

    static boolean completeManifestResponse(int status, String range) {
        if (status == 200) return true;
        long[] bytes = VirtualMediaRange.contentRange(range);
        return status == 206 && bytes != null && bytes[0] == 0 && bytes[1] == bytes[2] - 1;
    }

    private static boolean isHLSResponse(Response response, String url) throws IOException {
        return response.body() != null && (HLSManifest.isHLS(response.header("Content-Type"), url)
                || (response.body().source().request(7) && response.body().source().buffer().clone().readUtf8(7).equals("#EXTM3U")));
    }

    static URI providerProxyURI(String rawURL) {
        try {
            URI value = requireHTTPMediaURI(rawURL);
            String host = value.getHost().toLowerCase(Locale.ROOT);
            boolean loopback = "localhost".equals(host)
                    || "127.0.0.1".equals(host)
                    || "::1".equals(host) || "[::1]".equals(host);
            String path = value.getPath() == null ? "" : value.getPath();
            return loopback
                    && (value.getPort() == BridgeServer.PORT
                    || FongMiCompatProxyServer.owns(value))
                    && ("/proxy".equals(path) || path.startsWith("/proxy/"))
                    && !path.startsWith("/proxy/media/")
                    && !path.startsWith(BridgeTimeshiftSessionRegistry.PREFIX)
                    ? value
                    : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static SessionMediaResponse executeSessionMedia(
            URI initialUpstream,
            Map<String, String> initialHeaders,
            boolean headersOnly,
            MediaRequestNetworkPolicy networkPolicy, MediaRequestLifetime lifetime
    ) throws IOException {
        return executeSessionMedia(initialUpstream, initialHeaders, headersOnly, networkPolicy, lifetime, false);
    }

    private static SessionMediaResponse executeSessionMedia(
            URI initialUpstream, Map<String, String> initialHeaders, boolean headersOnly,
            MediaRequestNetworkPolicy networkPolicy, MediaRequestLifetime lifetime,
            boolean boundedDASHRead) throws IOException {
        URI upstream = initialUpstream;
        LinkedHashMap<String, String> headers = new LinkedHashMap<>(
                initialHeaders
        );
        int redirects = 0;
        while (true) {
            Request.Builder request = new Request.Builder()
                    .url(upstream.toString());
            for (Map.Entry<String, String> entry : headers.entrySet()) {
                request.header(entry.getKey(), entry.getValue());
            }
            // Avoid transparent gzip conversion so range offsets always
            // describe the exact bytes delivered to the player.
            request.header("Accept-Encoding", "identity");
            if (headersOnly) request.head(); else request.get();

            OkHttpClient mediaClient = networkPolicy.client(SESSION_MEDIA_CLIENT);
            if (boundedDASHRead) mediaClient = mediaClient.newBuilder()
                    .connectTimeout(8, TimeUnit.SECONDS).readTimeout(12, TimeUnit.SECONDS).build();
            Call call = mediaClient.newCall(request.build());
            lifetime.attach(call::cancel);
            lifetime.checkConnected();
            Response response = call.execute();
            if (networkPolicy.source != null) {
                // FongMi's interceptor owns the entire redirect chain so a
                // matched proxy remains selected until another rule replaces it.
                URI finalURL = requireSessionMediaURI(response.request().url().toString());
                LinkedHashMap<String, String> finalHeaders = new LinkedHashMap<>();
                for (String name : response.request().headers().names()) finalHeaders.put(name, response.request().header(name));
                com.github.catvod.net.HostRedirectPolicy followed = response.request().tag(com.github.catvod.net.HostRedirectPolicy.class);
                return new SessionMediaResponse(response, call, finalURL, finalHeaders,
                        followed == null ? 0 : followed.redirects.size());
            }
            String location = response.header("Location");
            if (!isRedirect(response.code())
                    || location == null
                    || location.trim().isEmpty()) {
                return new SessionMediaResponse(
                        response,
                        call,
                        upstream,
                        headers,
                        redirects
                );
            }
            if (redirects >= MAX_MEDIA_REDIRECTS) {
                response.close();
                throw new IOException("Too many upstream media redirects");
            }

            final URI redirected;
            try {
                redirected = requireSessionMediaURI(
                        upstream.resolve(location).toString()
                );
            } catch (IllegalArgumentException ignored) {
                response.close();
                // A parser exception may include the signed Location value.
                throw new IOException("Invalid upstream media redirect");
            } catch (IOException error) {
                response.close();
                throw error;
            }
            response.close();
            redirects++;
            if (!sameOrigin(initialUpstream, redirected)) {
                stripCrossOriginProviderHeaders(headers);
            }
            upstream = redirected;
        }
    }

    private static DashResumingInputStream.Segment dashSegment(SessionMediaResponse media,
            long requestedStart, long requestedEnd) throws IOException {
        Response response = media.response;
        long[] range = VirtualMediaRange.contentRange(response.header("Content-Range"));
        if (response.code() != 206 || response.body() == null || range == null
                || range[0] != requestedStart || range[1] != (requestedEnd < 0 ? range[2]-1 : Math.min(requestedEnd, range[2]-1))
                || response.body().contentLength() != range[1]-range[0]+1)
            throw new DashResumingInputStream.InvalidRange();
        String etag = response.header("ETag");
        if (etag != null && etag.startsWith("W/")) etag = null;
        return new DashResumingInputStream.Segment(range[0], range[1], range[2], etag,
                media.upstream.toString(), response.body().byteStream(), () -> { media.call.cancel(); response.close(); });
    }

    private static void writeResumableDASH(BufferedOutputStream output, SessionMediaResponse initial,
            BridgeMediaSessionRegistry.Session session, String fingerprint, java.util.List<String> upstreams,
            String requestedRange, MediaRequestNetworkPolicy policy, MediaRequestLifetime lifetime,
            String requestID) throws IOException {
        long[] requested = VirtualMediaRange.requestedRange(requestedRange == null ? "bytes=0-" : requestedRange);
        if (requested == null) throw new DashResumingInputStream.InvalidRange();
        java.util.List<String> candidates = new java.util.ArrayList<>();
        candidates.add(initial.upstream.toString());
        for (String url : upstreams) if (!candidates.contains(url)) candidates.add(url);
        DashResumingInputStream.Guard guard = () -> {
            lifetime.checkConnected();
            synchronized (session) {
                if (!session.isCurrent() || BridgeMediaSessionRegistry.get(session.id) != session
                        || !fingerprint.equals(session.upstreamFingerprint)) throw new ProviderMediaEpoch.Changed();
            }
        };
        DashResumingInputStream stream = new DashResumingInputStream(
                dashSegment(initial, requested[0], requested[1]), (offset, end, attempt) -> {
                    guard.check();
                    URI candidate = requireSessionMediaURI(candidates.get((attempt-1) % candidates.size()));
                    Map<String, String> headers = new LinkedHashMap<>(initial.headers);
                    if (!sameOrigin(initial.upstream, candidate)) stripCrossOriginProviderHeaders(headers);
                    putHeaderIgnoreCase(headers, "Range", "bytes=" + offset + "-" + end);
                    SessionMediaResponse next = executeSessionMedia(candidate, headers, false, policy, lifetime, true);
                    try { return dashSegment(next, offset, end); }
                    catch (IOException invalid) { next.call.cancel(); next.response.close(); throw invalid; }
                }, guard, (attempt, offset, cause) -> Log.i(TAG, "DashResume request=" + requestID
                    + " session=" + shortHash(session.id) + " attempt=" + attempt + " offset=" + offset + " cause=" + cause));
        writeProxy(output, new Object[]{206, initial.response.header("Content-Type", "application/octet-stream"),
                stream, mediaResponseHeaders(initial.response)}, false);
    }

    private static boolean isRedirect(int status) {
        return status == 300
                || status == 301
                || status == 302
                || status == 303
                || status == 307
                || status == 308;
    }

    private static boolean sameOrigin(URI left, URI right) {
        return left.getScheme().equalsIgnoreCase(right.getScheme())
                && left.getHost().equalsIgnoreCase(right.getHost())
                && effectivePort(left) == effectivePort(right);
    }

    private static int effectivePort(URI uri) {
        return uri.getPort() < 0 ? defaultPort(uri) : uri.getPort();
    }

    private static void stripCrossOriginProviderHeaders(
            Map<String, String> headers
    ) {
        headers.entrySet().removeIf(entry -> {
            String name = entry.getKey().toLowerCase(Locale.ROOT);
            // These are ordinary representation/request preferences. Referer
            // and Origin are intentionally retained because many media CDNs
            // validate the provider page across an origin boundary. Cookies,
            // Authorization and arbitrary token headers never cross it.
            return !("range".equals(name)
                    || "if-range".equals(name)
                    || "user-agent".equals(name)
                    || "referer".equals(name)
                    || "origin".equals(name)
                    || "accept".equals(name)
                    || "accept-language".equals(name));
        });
    }

    private static final class SessionMediaResponse {
        final Response response;
        final Call call;
        final URI upstream;
        final Map<String, String> headers;
        final int redirects;

        SessionMediaResponse(
                Response response,
                Call call,
                URI upstream,
                Map<String, String> headers,
                int redirects
        ) {
            this.response = response;
            this.call = call;
            this.upstream = upstream;
            this.headers = new LinkedHashMap<>(headers);
            this.redirects = redirects;
        }
    }

    private static Map<String, String> mediaResponseHeaders(Response response) {
        Map<String, String> responseHeaders = new LinkedHashMap<>();
        for (String name : FORWARDED_MEDIA_RESPONSE_HEADERS) {
            String value = response.header(name);
            if (value != null && !value.trim().isEmpty()) {
                responseHeaders.put(name, value);
            }
        }
        return responseHeaders;
    }

    private static void writeDirectMedia(
            BufferedOutputStream output,
            String rawURL,
            Map<String, String> clientHeaders,
            boolean headersOnly
    ) throws IOException {
        URI upstream = requireRemoteMediaURI(rawURL);
        String requestID = UUID.randomUUID().toString().substring(0, 8);
        Request.Builder request = new Request.Builder().url(upstream.toString());
        StringBuilder forwardedNames = new StringBuilder();
        for (String name : FORWARDED_MEDIA_REQUEST_HEADERS) {
            String value = clientHeaders.get(name);
            if (value != null && !value.trim().isEmpty()) {
                request.header(name, value);
                if (forwardedNames.length() > 0) forwardedNames.append(',');
                forwardedNames.append(name);
            }
        }
        // Avoid OkHttp's transparent gzip conversion. Byte offsets and
        // Content-Range must describe the exact bytes libmpv receives.
        request.header("Accept-Encoding", "identity");
        if (headersOnly) {
            request.head();
        } else {
            request.get();
        }

        final Response mediaResponse;
        final Call mediaCall = MediaRequestNetworkPolicy.direct().client(MEDIA_CLIENT).newCall(request.build());
        try {
            mediaResponse = mediaCall.execute();
        } catch (IOException error) {
            Log.w(
                    TAG,
                    "Media request=" + requestID
                            + " hostHash=" + shortHash(
                                    upstream.getHost().toLowerCase(Locale.ROOT)
                            )
                            + " status=transport_error"
                            + " error=" + error.getClass().getSimpleName()
                            + " method=" + (headersOnly ? "HEAD" : "GET")
                            + " headers=" + forwardedNames
            );
            writeJSON(output, 502, failure("Upstream media request failed"));
            return;
        }
        try (Response response = mediaResponse) {
            Log.i(
                    TAG,
                    "Media request=" + requestID
                            + " hostHash=" + Integer.toHexString(
                                    upstream.getHost().toLowerCase(Locale.ROOT).hashCode()
                            )
                            + " status=" + response.code()
                            + " method=" + (headersOnly ? "HEAD" : "GET")
                            + " headers=" + forwardedNames
            );
            try {
                writeMediaResponse(output, response, headersOnly);
            } catch (IOException error) {
                mediaCall.cancel();
                throw error;
            }
        }
    }

    private static void writeMediaResponse(
            BufferedOutputStream output,
            Response response,
            boolean headersOnly
    ) throws IOException {
        writeMediaResponse(output, response, headersOnly, null);
    }

    private static void writeMediaResponse(
            BufferedOutputStream output, Response response, boolean headersOnly, String normalizedRange
    ) throws IOException {
        writeMediaResponse(output, response, headersOnly, normalizedRange, null);
    }

    private static void writeMediaResponse(
            BufferedOutputStream output, Response response, boolean headersOnly, String normalizedRange,
            BridgeMediaSessionRegistry.Session session
    ) throws IOException {
        ResponseBody responseBody = response.body();
        InputStream body = responseBody == null ? new ByteArrayInputStream(new byte[0]) : responseBody.byteStream();
        if (session != null) body = session.guardStream(body);
        String contentType = response.header(
                "Content-Type",
                "application/octet-stream"
        );
        Map<String, String> headers = mediaResponseHeaders(response);
        if (normalizedRange != null) putHeaderIgnoreCase(headers, "Content-Range", normalizedRange);
        writeProxy(
                output,
                new Object[] {
                        response.code(),
                        contentType,
                        body,
                        headers
                },
                headersOnly
        );
    }

    private static boolean hasHeaderIgnoreCase(
            Map<String, String> headers,
            String expected
    ) {
        for (String name : headers.keySet()) {
            if (name.equalsIgnoreCase(expected)) return true;
        }
        return false;
    }

    private static void putHeaderIgnoreCase(
            Map<String, String> headers,
            String name,
            String value
    ) {
        String matched = null;
        for (String existing : headers.keySet()) {
            if (existing.equalsIgnoreCase(name)) {
                matched = existing;
                break;
            }
        }
        if (matched != null) headers.remove(matched);
        headers.put(name, value);
    }

    private static String redactedHeaderNames(Map<String, String> headers) {
        StringBuilder output = new StringBuilder();
        for (String name : headers.keySet()) {
            if (output.length() > 0) output.append(',');
            output.append(name.toLowerCase(Locale.ROOT));
        }
        return output.toString();
    }

    private static String shortHash(String value) {
        return Integer.toHexString(value == null ? 0 : value.hashCode());
    }

    private static URI requireRemoteMediaURI(String rawURL) throws IOException {
        URI value = requireHTTPMediaURI(rawURL);
        String host = value.getHost();
        String normalizedHost = host.toLowerCase(Locale.ROOT);
        if ("localhost".equals(normalizedHost)
                || "127.0.0.1".equals(normalizedHost)
                || "::1".equals(normalizedHost)) {
            throw new IOException("Recursive loopback media URL is not allowed");
        }
        return value;
    }

    private static URI requireSessionMediaURI(String rawURL) throws IOException {
        URI value = requireHTTPMediaURI(rawURL);
        String normalizedHost = value.getHost().toLowerCase(Locale.ROOT);
        boolean loopback = "localhost".equals(normalizedHost)
                || "127.0.0.1".equals(normalizedHost)
                || "::1".equals(normalizedHost);
        if (!loopback) return value;
        int port = value.getPort() < 0 ? defaultPort(value) : value.getPort();
        String path = value.getPath() == null ? "" : value.getPath();
        if (port == PORT
                && (path.startsWith("/proxy/media/")
                || path.startsWith("/v1/media-sessions/")
                || "/v1/media".equals(path))) {
            throw new IOException("Recursive media session URL is not allowed");
        }
        return value;
    }

    private static URI requireHTTPMediaURI(String rawURL) throws IOException {
        if (rawURL == null || rawURL.trim().isEmpty()) {
            throw new IOException("Missing media URL");
        }
        final URI value;
        try {
            value = URI.create(rawURL.trim());
        } catch (IllegalArgumentException ignored) {
            // Do not retain the parser exception as a cause: its message can
            // contain the complete signed URL, which must not enter logcat.
            throw new IOException("Invalid media URL");
        }
        String scheme = value.getScheme();
        String host = value.getHost();
        if (scheme == null
                || !("http".equalsIgnoreCase(scheme)
                || "https".equalsIgnoreCase(scheme))
                || host == null
                || host.trim().isEmpty()) {
            throw new IOException("Media URL must be HTTP(S)");
        }
        return value;
    }

    private static int defaultPort(URI uri) {
        return "https".equalsIgnoreCase(uri.getScheme()) ? 443 : 80;
    }

    static void writeProxy(
            BufferedOutputStream output,
            Object[] response,
            boolean headersOnly
    ) throws IOException {
        String requestID = MEDIA_READ_REQUEST.get();
        MediaRelay.Observer observer = requestID == null ? MediaRelay.QUIET : new MediaRelay.Observer() {
            public void firstByte(long elapsed) {
                Log.i(TAG, "MediaFirstByte request=" + requestID + " relayMs=" + elapsed / 1_000_000);
            }
            public void finished(long bytes, long elapsed, long reads, long maxRead, String termination) {
                Log.i(TAG, "MediaReadEnd request=" + requestID + " bytes=" + bytes
                        + " elapsedMs=" + elapsed / 1_000_000 + " readMs=" + reads / 1_000_000
                        + " maxReadMs=" + maxRead / 1_000_000 + " termination=" + termination);
            }
        };
        try {
            ProxyResponse.relay(output, response, headersOnly, observer);
        } catch (MediaRelay.Failure error) {
            throw new MediaResponseCommittedException(error, error.bytesWritten, error.category);
        } catch (IOException error) {
            // Metadata validation occurs before any response bytes are sent.
            // A committed/truncated stream must never get a second HTTP body.
            Log.w(TAG, "Invalid proxy metadata diagnostic=" + BridgeProxyFailure.diagnostic(error));
            writeMediaFailure(output, "plugin", "Invalid Spider proxy response metadata");
        }
    }

    private static final ThreadLocal<String> MEDIA_READ_REQUEST = new ThreadLocal<>();

    // Only byte-range syntax can reach diagnostics; never arbitrary headers.
    static String safeByteMetadata(String value) {
        if (value == null) return "unknown";
        if (value.length() > 96 || !value.matches("(?:bytes[= ])?[0-9*/-]+")) return "invalid";
        return value.replace(' ', ':');
    }

    private static boolean validProxyResponse(Object[] response) {
        return response != null
                && response.length >= 3
                && response[0] instanceof Integer
                && response[1] instanceof String
                && response[2] instanceof InputStream;
    }

    private static final class MediaResponseCommittedException
            extends IOException {
        final long bytesWritten;
        final String category;

        MediaResponseCommittedException(
                IOException cause,
                long bytesWritten,
                String category
        ) {
            super("Media response ended after headers were committed", cause);
            this.bytesWritten = bytesWritten;
            this.category = category == null ? "relay_failed" : category;
        }
    }

    static void writeJSON(
            BufferedOutputStream output,
            int status,
            JSONObject object
    ) throws IOException {
        writeBytes(output, status, "application/json; charset=utf-8", object.toString().getBytes(StandardCharsets.UTF_8));
    }

    private static void writeMediaFailure(BufferedOutputStream output, String kind, String message) throws IOException {
        writeBytes(output, 502, "application/json; charset=utf-8",
                failure(message).toString().getBytes(StandardCharsets.UTF_8), kind);
    }

    private static void writeBytes(
            BufferedOutputStream output,
            int status,
            String contentType,
            byte[] data
    ) throws IOException {
        writeBytes(output, status, contentType, data, null);
    }

    private static void writeBytes(BufferedOutputStream output, int status,
            String contentType, byte[] data, String terminalMediaFailure) throws IOException {
        terminalMediaFailure = status == 502 ? MediaFailureState.terminalReason(terminalMediaFailure) : null;
        String reason = status == 200 ? "OK" : "Error";
        String headers = "HTTP/1.1 " + status + " " + reason + "\r\n"
                + "Content-Type: " + contentType + "\r\n"
                + "Content-Length: " + data.length + "\r\n"
                + (terminalMediaFailure == null ? "" : "X-OKVideoMac-Media-Failure: " + terminalMediaFailure + "\r\n")
                + "Connection: close\r\n\r\n";
        output.write(headers.getBytes(StandardCharsets.US_ASCII));
        output.write(data);
        output.flush();
    }
}
