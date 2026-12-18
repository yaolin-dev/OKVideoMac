package com.github.catvod.crawler;

import android.content.Context;

import com.github.catvod.net.OkHttp;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import okhttp3.Dns;
import okhttp3.OkHttpClient;

public abstract class Spider implements AutoCloseable {

    public String siteKey;
    public com.github.catvod.net.Net net;
    public com.github.catvod.utils.Local local;
    public final com.github.catvod.utils.Js js = new com.github.catvod.utils.Js();
    private final com.github.catvod.utils.Dialog dialog = new com.github.catvod.utils.Dialog();

    public org.json.JSONObject dialog(org.json.JSONObject options) throws Exception { return dialog.show(options); }
    public org.json.JSONObject dialog(org.json.JSONObject options, com.github.catvod.utils.Dialog.Callback callback) throws Exception {
        return dialog.show(options, callback);
    }
    public final void closeDialog() { dialog.close(); }
    public android.app.Activity getActivity() { return com.github.catvod.Runtime.activity(); }
    public String proxyUrl() { return proxyUrl(java.util.Collections.emptyMap()); }
    public String proxyUrl(Map<String, String> params) { return proxyUrl(params, true); }
    public String proxyUrl(Map<String, String> params, boolean local) {
        android.net.Uri.Builder builder = android.net.Uri.parse(com.github.catvod.Proxy.getUrl(local)).buildUpon()
                .appendQueryParameter("do", "jar").appendQueryParameter("siteKey", siteKey);
        if (params != null) for (Map.Entry<String, String> item : params.entrySet()) {
            if ("do".equals(item.getKey()) || "siteKey".equals(item.getKey())) throw new IllegalArgumentException("Reserved proxy parameter");
            builder.appendQueryParameter(item.getKey(), item.getValue());
        }
        return builder.build().toString();
    }
    public String danmakuUrl(String id) { return danmakuUrl(siteKey, id); }
    public static String danmakuUrl(String siteKey, String id) {
        if (siteKey == null || siteKey.isEmpty() || id == null || id.isEmpty()) throw new IllegalArgumentException("Danmaku requires a site key and ID");
        return new android.net.Uri.Builder().scheme("spider").authority(siteKey).appendPath(id).build().toString();
    }
    public AutoCloseable danmaku(String id, java.util.function.Consumer<org.json.JSONObject> emit) throws Exception {
        throw new UnsupportedOperationException("CATVOD_COMPONENT_MISSING: live danmaku stream");
    }
    @Override public void close() {
        try { closeDialog(); } finally { try { js.close(); } finally { if (net != null) net.close(); } }
    }

    public static Dns safeDns() {
        return OkHttp.dns();
    }

    public static OkHttpClient client() {
        return OkHttp.client();
    }

    public void init(Context context) throws Exception {
    }

    public void init(Context context, String extend) throws Exception {
        init(context);
    }

    public String homeContent(boolean filter) throws Exception {
        return "{\"class\":[]}";
    }

    public String homeVideoContent() throws Exception {
        return "{\"list\":[]}";
    }

    public String categoryContent(String tid, String pg, boolean filter, HashMap<String, String> extend) throws Exception {
        return "{\"list\":[]}";
    }

    public String detailContent(List<String> ids) throws Exception {
        return "{\"list\":[]}";
    }

    public String searchContent(String key, boolean quick) throws Exception {
        return searchContent(key, quick, "1");
    }

    public String searchContent(String key, boolean quick, String pg) throws Exception {
        return "{\"list\":[]}";
    }

    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        return "{}";
    }

    public String liveContent(String url) throws Exception {
        return "";
    }

    public boolean manualVideoCheck() throws Exception {
        return false;
    }

    public boolean isVideoFormat(String url) throws Exception {
        return false;
    }

    public Object[] proxy(Map<String, String> params) throws Exception {
        return new Object[]{404, "text/plain", new java.io.ByteArrayInputStream(new byte[0])};
    }

    public String action(String action) throws Exception {
        return "{}";
    }

    public void destroy() {
    }
}
