package com.okvideomac.dexbridge;

import android.app.Activity;
import android.app.Dialog;
import android.graphics.Color;
import android.net.Uri;
import android.os.Looper;
import android.view.KeyEvent;
import android.view.ViewGroup;
import android.view.Window;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** A request-owned browser: guest URLs and cookies stay inside Android. */
final class BridgeConfigurationWebView {
    private static final Pattern HTTP_LINK = Pattern.compile(
            "https?://[^\\s<>\\\"'\\p{IsHan}，。；）]+", Pattern.CASE_INSENSITIVE);

    static boolean isWebURL(String value) {
        try {
            Uri uri = Uri.parse(value);
            return ("http".equalsIgnoreCase(uri.getScheme())
                    || "https".equalsIgnoreCase(uri.getScheme()))
                    && uri.getHost() != null && !uri.getHost().isEmpty()
                    && uri.getUserInfo() == null;
        } catch (Exception ignored) { return false; }
    }

    static String userAgent(android.content.Context context) {
        try {
            String value = WebSettings.getDefaultUserAgent(context.getApplicationContext());
            return value == null || value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0 ? "" : value;
        } catch (RuntimeException error) { return ""; }
    }

    // Extract only provider-authored explanatory text, never poster, episode,
    // cookie or arbitrary object fields. Links are suggestions, not commands;
    // opening one requires a user click in the Mac sheet or the same URL on
    // the explicitly clicked configuration card (selectedWebLink below).
    static List<String> linksFromResult(Object raw) {
        List<String> links = new ArrayList<>();
        try {
            Object value = raw instanceof String ? new JSONObject((String) raw) : raw;
            if (!(value instanceof JSONObject)) return links;
            JSONObject object = (JSONObject) value;
            collectText(object, links);
            JSONArray list = object.optJSONArray("list");
            if (list != null) {
                for (int i = 0; i < Math.min(list.length(), 16); i++) {
                    JSONObject row = list.optJSONObject(i);
                    if (row != null && row.optString("vod_play_url", "").isEmpty()) {
                        collectText(row, links);
                    }
                }
            }
        } catch (Exception ignored) { }
        return links;
    }

    /** A web entry declares its destination in the clicked card. Require the
     * exact same, unambiguous URL in the provider return; an arbitrary link in
     * a movie, login response or another settings result cannot open a page. */
    static String selectedWebLink(JSONObject payload, Object result) {
        String method = payload.optString("method", "");
        if ((!"detail".equals(method) && !"action".equals(method))
                || !DexSpiderRegistry.observesOptionalUI(payload, method)) return null;
        String text = payload.optString("configurationSelectionText", "");
        if (text.isEmpty()) return null;
        try {
            List<String> declared = linksFromResult(new JSONObject().put("content", text));
            List<String> returned = linksFromResult(result);
            return declared.size() == 1 && returned.contains(declared.get(0))
                    ? declared.get(0) : null;
        } catch (Exception ignored) { return null; }
    }

    private static void collectText(JSONObject object, List<String> links) {
        for (String key : new String[]{"vod_content", "content", "msg", "message"}) {
            String text = object.optString(key, "");
            Matcher matcher = HTTP_LINK.matcher(text.substring(0, Math.min(text.length(), 32768)));
            while (matcher.find() && links.size() < 8) {
                String url = matcher.group();
                if (isWebURL(url) && !links.contains(url)) links.add(url);
            }
        }
    }

    static boolean show(Activity activity, String interactionID, String url) {
        return activity instanceof BridgeActionActivity && open((BridgeActionActivity) activity, interactionID,
                BridgeProviderWebRequest.forURL(url));
    }

    static String unavailableMessage() {
        return supported() ? "Provider web interaction is unavailable"
                : "Update Android System WebView to use isolated provider login";
    }

    private static boolean supported() {
        return androidx.webkit.WebViewFeature.isFeatureSupported(androidx.webkit.WebViewFeature.MULTI_PROFILE)
                && androidx.webkit.WebViewFeature.isFeatureSupported(androidx.webkit.WebViewFeature.GET_COOKIE_INFO);
    }

    static boolean openResult(android.content.Context context, String interactionID, Object result) throws Exception {
        BridgeProviderWebRequest options = BridgeProviderWebRequest.fromResult(result);
        if (options == null) return false;
        BridgeActivity.prepareDialogHandoff(context, interactionID, true);
        if (!open(BridgeActionActivity.currentActivity(), interactionID, options)) {
            throw new IllegalStateException(unavailableMessage());
        }
        return true;
    }

    static boolean open(BridgeActionActivity activity, String id, BridgeProviderWebRequest options) {
        BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.binding(id);
        if (options == null || owner == null || activity == null || !id.equals(activity.ownedInteractionID())
                || !BridgeInteractionRegistry.ownsLatest(id) || BridgeInteractionRegistry.terminal(id)
                || activity.isFinishing() || activity.isDestroyed()) return false;
        if (!supported()) return false;
        // Reserve before posting; a fast provider return must not retire the UI.
        BridgeInteractionRegistry.expectProviderUI(id);
        activity.runOnUiThread(() -> {
            Session session = new Session(activity, id, options, owner);
            if (session.owns()) session.show();
        });
        return true;
    }

    private static final class Session {
        final BridgeActionActivity activity;
        final String id;
        final BridgeProviderWebRequest options;
        final BridgeProviderOwnerRegistry.Binding owner;
        boolean active = true;
        Dialog dialog;
        WebView web;
        TextView address, status;
        LinearLayout content, notice;
        Button retry;
        final android.os.Handler main = new android.os.Handler(Looper.getMainLooper());
        long browserGeneration;
        boolean pageReady;
        String mainURL = "";
        BridgeWebProfile profile;
        BridgeSiteCookies cookies;
        List<java.util.Map<String, String>> initial;
        final List<Dialog> prompts = new ArrayList<>();

        Session(BridgeActionActivity activity, String id, BridgeProviderWebRequest options,
                BridgeProviderOwnerRegistry.Binding owner) {
            this.activity = activity; this.id = id; this.options = options; this.owner = owner;
        }

        boolean owns() {
            return active && !activity.isFinishing() && !activity.isDestroyed()
                    && id.equals(activity.ownedInteractionID()) && BridgeInteractionRegistry.ownsLatest(id)
                    && !BridgeInteractionRegistry.terminal(id) && owner.sameOwner(BridgeProviderOwnerRegistry.binding(id));
        }

        void show() {
            try {
                cookies = DexSpiderRegistry.get(activity).webCookies(owner);
                dialog = new Dialog(activity) {
                    @Override public void dismiss() { dispose(); super.dismiss(); }
                };
                // Synchronously retire the previous browser before touching the
                // same profile. Its late callbacks cannot mutate this session.
                activity.attachConfigurationWebDialog(dialog);
                dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
                content = new LinearLayout(activity);
                content.setOrientation(LinearLayout.VERTICAL); content.setBackgroundColor(Color.WHITE);
                address = new TextView(activity); address.setTextColor(Color.DKGRAY);
                address.setPadding(12, 8, 12, 8); address.setMaxLines(2);
                LinearLayout toolbar = new LinearLayout(activity);
                Button back = new Button(activity); back.setText("‹"); back.setContentDescription("Back");
                back.setOnClickListener(v -> { if (owns() && web != null && web.canGoBack()) web.goBack(); });
                Button reload = new Button(activity); reload.setText("↻"); reload.setContentDescription("Reload");
                reload.setOnClickListener(v -> { if (owns()) startBrowser(); });
                Button close = new Button(activity); close.setText("×"); close.setContentDescription("Close");
                close.setOnClickListener(v -> cancel());
                for (Button button : new Button[]{back, reload, close}) toolbar.addView(button,
                        new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
                content.addView(address); content.addView(toolbar);
                notice = new LinearLayout(activity); notice.setOrientation(LinearLayout.VERTICAL);
                notice.setPadding(24, 24, 24, 24);
                status = new TextView(activity); status.setTextColor(Color.DKGRAY); status.setTextSize(16);
                status.setTag("configurationWebStatus"); notice.addView(status);
                retry = new Button(activity); retry.setText("重试打开网页"); retry.setTag("configurationWebRetry");
                retry.setOnClickListener(v -> { if (owns()) startBrowser(); }); notice.addView(retry);
                Button cancel = new Button(activity); cancel.setText("取消"); cancel.setOnClickListener(v -> cancel());
                notice.addView(cancel); content.addView(notice);
                dialog.setContentView(content);
                dialog.setOnKeyListener((d, key, event) -> {
                    if (owns() && key == KeyEvent.KEYCODE_BACK && event.getAction() == KeyEvent.ACTION_UP && web != null && web.canGoBack()) {
                        web.goBack(); return true;
                    }
                    return false;
                });
                dialog.setOnDismissListener(d -> dispose());
                dialog.setOnCancelListener(d -> cancel());
                dialog.show();
                dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
                startBrowser();
            } catch (RuntimeException failure) {
                dispose();
                if (BridgeInteractionRegistry.ownsLatest(id) && !BridgeInteractionRegistry.terminal(id)) {
                    BridgeInteractionRegistry.failed(id, "Provider web page could not be created");
                    BridgeActivity.providerCompleted(id);
                }
            }
        }

        boolean current(WebView browser, long generation) {
            return owns() && browser != null && web == browser && generation == browserGeneration;
        }

        boolean currentPage(WebView browser, long generation, String url) {
            return current(browser, generation) && sameDocument(url, mainURL) && sameDocument(url, browser.getUrl());
        }

        boolean currentMainResponse(WebView browser, long generation, String url) {
            // HTTP failure may precede onPageStarted. Network failure may
            // replace getUrl() with an internal error document. Either current
            // document identity is valid; a replaced WebView never is.
            return current(browser, generation)
                    && (sameDocument(url, mainURL) || sameDocument(url, browser.getUrl()));
        }

        static boolean sameDocument(String a, String b) {
            return a != null && b != null && a.split("#", 2)[0].equals(b.split("#", 2)[0]);
        }

        void startBrowser() {
            if (!owns()) return;
            releaseBrowser();
            showLoading("正在准备登录页面…");
            try {
                final long generation = ++browserGeneration;
                final WebView browser = new WebView(activity);
                web = browser;
                pageReady = false;
                mainURL = "";
                profile = new BridgeWebProfile(web, cookies, options,
                        () -> current(browser, generation), this::cookiesSynchronized,
                        message -> { if (current(browser, generation)) error(message); });
                final BridgeWebProfile browserProfile = profile;
                WebSettings settings = web.getSettings();
                String userAgent = userAgent(activity);
                if (!userAgent.isEmpty()) settings.setUserAgentString(userAgent);
                settings.setJavaScriptEnabled(true);
                settings.setDomStorageEnabled(true);
                settings.setAllowFileAccess(false);
                settings.setAllowContentAccess(false);
                settings.setAllowFileAccessFromFileURLs(false);
                settings.setAllowUniversalAccessFromFileURLs(false);
                settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
                web.setWebChromeClient(new android.webkit.WebChromeClient() {
                    @Override public boolean onJsAlert(WebView view, String origin, String message, android.webkit.JsResult result) {
                        if (!current(browser, generation)) { result.cancel(); return true; }
                        prompt(message, null, result, false, false); return true;
                    }
                    @Override public boolean onJsConfirm(WebView view, String origin, String message, android.webkit.JsResult result) {
                        if (!current(browser, generation)) { result.cancel(); return true; }
                        prompt(message, null, result, true, false); return true;
                    }
                    @Override public boolean onJsPrompt(WebView view, String origin, String message, String value, android.webkit.JsPromptResult result) {
                        if (!current(browser, generation)) { result.cancel(); return true; }
                        prompt(message, value, result, true, true); return true;
                    }
                });
                web.setWebViewClient(new WebViewClient() {
                    @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                        return !current(browser, generation) || navigate(request.getUrl().toString(), request.isForMainFrame());
                    }
                    @Override public boolean shouldOverrideUrlLoading(WebView view, String next) { return !current(browser, generation) || navigate(next, true); }
                    @Override public android.webkit.WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                        browserProfile.observeURL(request.getUrl().toString());
                        return null;
                    }
                    @Override public void onPageStarted(WebView view, String next, android.graphics.Bitmap icon) {
                        if (!current(browser, generation)) return;
                        browserProfile.observeURL(next);
                        boolean newNavigation = pageReady || !sameDocument(mainURL, next);
                        mainURL = next; pageReady = false;
                        Uri uri = Uri.parse(next);
                        address.setText(uri.getScheme() + "://" + uri.getAuthority());
                        showLoading("正在加载登录页面…");
                        if (newNavigation) watchLoad(browser, generation, next);
                    }
                    @Override public void onPageFinished(WebView view, String next) {
                        if (!currentPage(browser, generation, next)) return;
                        pageReady = true;
                        main.removeCallbacksAndMessages(null);
                        notice.setVisibility(android.view.View.GONE);
                        browserProfile.syncNow();
                    }
                    @Override public void onReceivedError(WebView view, WebResourceRequest request, android.webkit.WebResourceError failure) {
                        if (request.isForMainFrame() && currentMainResponse(browser, generation, request.getUrl().toString())) {
                            error(networkFailure(failure.getErrorCode()));
                        }
                    }
                    @Override public void onReceivedHttpError(WebView view, WebResourceRequest request, android.webkit.WebResourceResponse response) {
                        if (request.isForMainFrame() && currentMainResponse(browser, generation, request.getUrl().toString()) && response.getStatusCode() >= 400 && !isInteractiveChallenge(response)) {
                            error("登录页面请求失败（HTTP " + response.getStatusCode() + "）。请稍后重试。");
                        }
                    }
                    @Override public void onReceivedSslError(WebView view, android.webkit.SslErrorHandler handler, android.net.http.SslError failure) {
                        handler.cancel();
                        if (currentMainResponse(browser, generation, failure.getUrl())) error("登录页面的安全证书无法验证。请检查网络和系统时间。");
                    }
                    @Override public boolean onRenderProcessGone(WebView view, android.webkit.RenderProcessGoneDetail detail) {
                        if (current(browser, generation)) error(detail.didCrash()
                                ? "登录页面渲染进程异常退出。请重试。" : "登录页面渲染进程被系统停止。请重试。");
                        return true;
                    }
                });

                content.addView(web, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
                watchLoad(browser, generation, "");
                profile.start(() -> {
                    if (!current(browser, generation)) return;
                    if (initial == null) initial = options.snapshot(cookies::getCookie);
                    try {
                        BridgeConfigurationProxy.prepare(activity, id, browserProfile.manager, accepted -> {
                            if (!current(browser, generation)) return;
                            if (accepted) {
                                // WebView can defer onPageStarted until response
                                // headers arrive. The request has already begun.
                                mainURL = options.url;
                                showLoading("正在加载登录页面…");
                                watchLoad(browser, generation, mainURL);
                                browser.loadUrl(options.url);
                            } else error("无法准备登录会话，请重试。");
                        });
                    } catch (java.io.IOException failure) { error("登录网页代理暂不可用，请重试。"); }
                });
            } catch (RuntimeException failure) { error("无法创建登录页面，请重试。"); }
        }

        void showLoading(String message) {
            status.setText(message); retry.setVisibility(android.view.View.GONE);
            notice.setVisibility(android.view.View.VISIBLE);
        }

        void watchLoad(WebView browser, long generation, String url) {
            main.removeCallbacksAndMessages(null);
            main.postDelayed(() -> {
                if (current(browser, generation) && !pageReady && mainURL.equals(url))
                    showLoading("登录页面加载较慢，正在继续等待；也可以取消。");
            }, 15000);
            main.postDelayed(() -> {
                if (current(browser, generation) && !pageReady && mainURL.equals(url))
                    error(url.isEmpty() ? "准备登录会话超时，请重试。" : "登录页面加载超时（60 秒），请检查网络后重试。");
            }, 60000);
        }

        // A declared interactive verification page is still a usable document.
        // Preserve it for the user, as FongMi does; never auto-solve or bypass it.
        static boolean isInteractiveChallenge(android.webkit.WebResourceResponse response) {
            java.util.Map<String, String> headers = response.getResponseHeaders();
            if (headers == null) return false;
            for (java.util.Map.Entry<String, String> header : headers.entrySet()) {
                if ("cf-mitigated".equalsIgnoreCase(header.getKey()) && header.getValue() != null
                        && "challenge".equalsIgnoreCase(header.getValue().trim())) return true;
            }
            return false;
        }

        static String networkFailure(int code) {
            switch (code) {
                case WebViewClient.ERROR_HOST_LOOKUP: return "无法解析登录页面地址，请检查网络或 DNS。";
                case WebViewClient.ERROR_CONNECT: return "无法连接登录服务器，请检查网络后重试。";
                case WebViewClient.ERROR_TIMEOUT: return "登录服务器响应超时，请稍后重试。";
                case WebViewClient.ERROR_FAILED_SSL_HANDSHAKE: return "无法建立安全连接，请检查网络和系统时间。";
                default: return "登录页面加载失败（网络错误 " + code + "），请重试。";
            }
        }

        void cancel() {
            BridgeInteractionRegistry.cancel(id, "webCancelled");
            dialog.dismiss();
            BridgeActivity.providerCompleted(id);
        }

        void releaseBrowser() {
            main.removeCallbacksAndMessages(null);
            pageReady = false;
            if (profile != null) { profile.close(); profile = null; }
            ++browserGeneration;
            for (Dialog prompt : new ArrayList<>(prompts)) prompt.dismiss();
            prompts.clear();
            BridgeConfigurationProxy.release(id);
            WebView previous = web; web = null;
            if (previous != null) {
                content.removeView(previous);
                previous.stopLoading(); previous.destroy();
            }
        }

        void prompt(String message, String value, android.webkit.JsResult result, boolean cancellable, boolean text) {
            if (!owns()) { result.cancel(); return; }
            java.util.concurrent.atomic.AtomicBoolean settled = new java.util.concurrent.atomic.AtomicBoolean();
            Runnable cancel = () -> { if (settled.compareAndSet(false, true)) result.cancel(); };
            android.widget.EditText input = text ? new android.widget.EditText(activity) : null;
            if (input != null) input.setText(value);
            android.app.AlertDialog.Builder builder = new android.app.AlertDialog.Builder(activity).setMessage(message)
                    .setPositiveButton(android.R.string.ok, (d, w) -> {
                        if (!settled.compareAndSet(false, true)) return;
                        if (!owns()) result.cancel();
                        else if (text) ((android.webkit.JsPromptResult) result).confirm(input.getText().toString());
                        else result.confirm();
                    }).setOnCancelListener(d -> cancel.run());
            if (input != null) builder.setView(input);
            if (cancellable) builder.setNegativeButton(android.R.string.cancel, (d, w) -> cancel.run());
            android.app.AlertDialog prompt = builder.create();
            prompt.setOnDismissListener(d -> { prompts.remove(prompt); cancel.run(); });
            prompts.add(prompt); prompt.show();
        }

        boolean navigate(String next, boolean mainFrame) {
            if (!owns()) return true;
            if (mainFrame && "tv-spider://close".equals(next) && BridgeConfigurationProxy.allowsClose(id, web.getUrl())) {
                dialog.dismiss(); return true;
            }
            return !BridgeProviderWebRequest.validURL(next);
        }

        void cookiesSynchronized() {
            if (!owns() || !pageReady || web == null || initial == null || !options.complete(web.getUrl(), cookies::getCookie, initial)) return;
            BridgeInteractionRegistry.providerWebCompleted(id);
            dialog.dismiss();
            BridgeActivity.providerCompleted(id);
        }

        void error(String message) {
            if (!owns()) return;
            releaseBrowser();
            status.setText(message);
            retry.setVisibility(android.view.View.VISIBLE);
            notice.setVisibility(android.view.View.VISIBLE);
            BridgeInteractionRegistry.recordEvent(id, "webError", message);
        }

        void dispose() {
            if (!active) return;
            releaseBrowser();
            active = false;
        }
    }
}
