package com.okvideomac.dexbridge;

import android.net.Uri;
import com.github.catvod.bean.Doh;
import com.github.catvod.bean.Header;
import com.github.catvod.bean.Proxy;
import com.github.catvod.net.OkHttp;
import com.google.common.net.InetAddresses;
import com.google.gson.JsonParser;
import okhttp3.HttpUrl;
import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/** Captured input bytes, never a mutable global setting or a caller-owned JSON object. */
final class ConfigurationNetworkPolicy {
    static final ConfigurationNetworkPolicy SYSTEM = new ConfigurationNetworkPolicy("{\"headers\":[],\"proxy\":[]}", true);
    final String identity;
    final boolean empty;

    private ConfigurationNetworkPolicy(JSONObject value, boolean empty) {
        this(canonical(value), empty);
    }
    private ConfigurationNetworkPolicy(String canonicalValue, boolean empty) {
        this.identity = canonicalValue;
        this.empty = empty;
    }

    static ConfigurationNetworkPolicy fromRequest(JSONObject request) {
        Object value = request.opt("networkPolicy");
        if (value == null || value == JSONObject.NULL) return SYSTEM;
        if (!(value instanceof JSONObject)) throw invalid();
        return parse((JSONObject) value);
    }

    static ConfigurationNetworkPolicy parse(JSONObject input) {
        try {
            if (input == null) input = new JSONObject();
            if (input.toString().getBytes(StandardCharsets.UTF_8).length > 256 * 1024) throw invalid();
            JSONObject value = new JSONObject();
            Object dns = input.opt("doh");
            if (dns != null && dns != JSONObject.NULL) {
                if (!(dns instanceof JSONObject)) throw invalid();
                JSONObject item = (JSONObject) dns;
                HttpUrl url = HttpUrl.parse(string(item, "url", 8192));
                if (url == null || !url.username().isEmpty() || !url.password().isEmpty() || url.fragment() != null) throw invalid();
                JSONArray ips = strings(array(item, "ips", 64), 256, true);
                for (int i = 0; i < ips.length(); i++) if (!InetAddresses.isInetAddress(ips.getString(i))) throw invalid();
                value.put("doh", new JSONObject().put("name", "")
                        .put("url", url.toString()).put("ips", ips));
            }
            JSONArray proxies = new JSONArray();
            JSONArray sourceProxies = array(input, "proxy", 64);
            for (int i = 0; i < sourceProxies.length(); i++) {
                JSONObject item = sourceProxies.getJSONObject(i);
                JSONArray hosts = strings(array(item, "hosts", 128), 1024, false);
                JSONArray sourceURLs = strings(array(item, "urls", 32), 8192, false);
                if (hosts.length() == 0 || sourceURLs.length() == 0) throw invalid();
                JSONArray urls = new JSONArray();
                for (int j = 0; j < sourceURLs.length(); j++) {
                    Uri uri = Uri.parse(sourceURLs.getString(j));
                    String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
                    if (!(scheme.startsWith("http") || scheme.startsWith("socks")) || uri.getHost() == null
                            || uri.getHost().isEmpty() || uri.getPort() < 1 || uri.getPort() > 65535
                            || uri.getQuery() != null || uri.getFragment() != null) throw invalid();
                    urls.put(uri.buildUpon().scheme(scheme).build().toString());
                }
                proxies.put(new JSONObject().put("name", "")
                        .put("hosts", hosts).put("urls", urls));
            }
            JSONArray headers = new JSONArray();
            JSONArray sourceHeaders = array(input, "headers", 256);
            for (int i = 0; i < sourceHeaders.length(); i++) {
                JSONObject item = sourceHeaders.getJSONObject(i);
                String host = string(item, "host", 1024);
                if (host.trim().isEmpty()) continue;
                JSONObject supplied = item.getJSONObject("header"), normalized = new JSONObject();
                if (supplied.length() > 128) throw invalid();
                java.util.Iterator<String> keys = supplied.keys();
                while (keys.hasNext()) {
                    String key = keys.next(), content = string(supplied, key, 16_384);
                    if (key.isEmpty() || key.length() > 256 || breaksLine(key) || breaksLine(content)) throw invalid();
                    normalized.put(key, content);
                }
                headers.put(new JSONObject().put("host", host).put("header", normalized));
            }
            value.put("proxy", proxies).put("headers", headers);
            return new ConfigurationNetworkPolicy(value, !value.has("doh") && proxies.length() == 0 && headers.length() == 0);
        } catch (Exception error) {
            // Values can contain proxy credentials. Never echo parse exceptions.
            throw invalid();
        }
    }

    JSONObject json() {
        try { return new JSONObject(identity); }
        catch (Exception impossible) { throw new AssertionError(impossible); }
    }

    /** Called only while holding the configuration policy's exclusive lease. */
    void apply() {
        JSONObject value = json();
        Doh dns = value.has("doh") ? Doh.objectFrom(value.optJSONObject("doh").toString()) : null;
        List<Proxy> proxies = Proxy.arrayFrom(JsonParser.parseString(value.optJSONArray("proxy").toString()));
        List<Header> headers = Header.arrayFrom(JsonParser.parseString(value.optJSONArray("headers").toString()));
        // Construct/validate before changing process-global state.
        for (Proxy proxy : proxies) {
            proxy.init();
            if (proxy.getProxies().size() != proxy.getUrls().size()) throw invalid();
        }
        OkHttp.evictPolicyConnections();
        OkHttp.dns().setDoh(dns);
        OkHttp.selector().clear();
        OkHttp.selector().addAll(proxies);
        OkHttp.responseInterceptor().clear();
        OkHttp.responseInterceptor().addAll(headers);
        // Legacy SDK auth caches must not follow a different configuration.
        // Net requests with explicit Auth.Context keep their own account state.
        OkHttp.requestInterceptor().clear();
        OkHttp.authInterceptor().clear();
    }

    @Override public boolean equals(Object other) {
        return other instanceof ConfigurationNetworkPolicy && identity.equals(((ConfigurationNetworkPolicy) other).identity);
    }
    @Override public int hashCode() { return identity.hashCode(); }

    private static JSONArray array(JSONObject item, String key, int maximum) throws Exception {
        Object value = item.opt(key);
        if (value == null || value == JSONObject.NULL) return new JSONArray();
        if (!(value instanceof JSONArray) || ((JSONArray) value).length() > maximum) throw invalid();
        return (JSONArray) value;
    }
    private static JSONArray strings(JSONArray source, int maximum, boolean trim) throws Exception {
        JSONArray result = new JSONArray();
        for (int i = 0; i < source.length(); i++) {
            Object raw = source.get(i);
            if (!(raw instanceof String)) throw invalid();
            String value = trim ? ((String) raw).trim() : (String) raw;
            if (value.isEmpty() || value.getBytes(StandardCharsets.UTF_8).length > maximum) throw invalid();
            result.put(value);
        }
        return result;
    }
    private static String string(JSONObject item, String key, int maximum) throws Exception {
        Object value = item.get(key);
        if (!(value instanceof String) || ((String) value).getBytes(StandardCharsets.UTF_8).length > maximum) throw invalid();
        return (String) value;
    }
    private static boolean breaksLine(String value) {
        return value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0 || value.indexOf('\0') >= 0;
    }
    private static IllegalArgumentException invalid() {
        return new IllegalArgumentException("Invalid source network policy; no fallback was applied");
    }
    private static String canonical(Object value) {
        if (value instanceof JSONObject) {
            JSONObject object = (JSONObject) value;
            List<String> keys = new ArrayList<>(); object.keys().forEachRemaining(keys::add);
            Collections.sort(keys);
            List<String> pairs = new ArrayList<>();
            for (String key : keys) pairs.add(JSONObject.quote(key) + ":" + canonical(object.opt(key)));
            return "{" + String.join(",", pairs) + "}";
        }
        if (value instanceof JSONArray) {
            JSONArray array = (JSONArray) value; List<String> items = new ArrayList<>();
            for (int i = 0; i < array.length(); i++) items.add(canonical(array.opt(i)));
            return "[" + String.join(",", items) + "]";
        }
        return value == null || value == JSONObject.NULL ? "null" : JSONObject.quote((String) value);
    }
}
