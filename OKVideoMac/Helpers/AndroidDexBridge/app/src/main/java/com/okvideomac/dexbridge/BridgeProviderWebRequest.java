package com.okvideomac.dexbridge;

import org.json.JSONArray;
import org.json.JSONObject;
import okhttp3.HttpUrl;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;

/** FongMi Web's URL, mode and any-group cookie completion contract. */
final class BridgeProviderWebRequest {
    final String url;
    final boolean view;
    final List<Group> groups;

    private BridgeProviderWebRequest(String url, boolean view, List<Group> groups) {
        this.url = url; this.view = view; this.groups = Collections.unmodifiableList(groups);
    }

    static BridgeProviderWebRequest parse(String json) {
        if (json == null || json.length() > 262144) return null;
        try { return parse(new JSONObject(json)); } catch (Exception ignored) { return null; }
    }

    static BridgeProviderWebRequest parse(JSONObject object) {
        if (object == null || !(object.opt("url") instanceof String)) return null;
        String url = object.optString("url");
        if (!validURL(url)) return null;
        Object mode = object.opt("mode");
        if (mode != null && mode != JSONObject.NULL && !"browser".equals(mode) && !"view".equals(mode)) return null;
        List<Group> groups = new ArrayList<>();
        Object raw = object.opt("cookie");
        if (raw != null && raw != JSONObject.NULL) {
            if (!(raw instanceof JSONArray)) return null;
            JSONArray array = (JSONArray) raw;
            if (array.length() > 64) return null;
            for (int i = 0; i < array.length(); i++) {
                JSONObject group = array.optJSONObject(i);
                if (group == null) return null;
                Object rawURL = group.opt("url");
                String groupURL = rawURL == null || rawURL == JSONObject.NULL ? url : rawURL instanceof String ? (String) rawURL : "";
                JSONArray keys = group.optJSONArray("keys");
                if (!validURL(groupURL) || keys == null || keys.length() == 0 || keys.length() > 128) return null;
                List<String> names = new ArrayList<>();
                for (int j = 0; j < keys.length(); j++) {
                    Object key = keys.opt(j);
                    if (!(key instanceof String) || !validKey((String) key)) return null;
                    names.add((String) key);
                }
                groups.add(new Group(groupURL, names));
            }
        }
        return new BridgeProviderWebRequest(url, "view".equals(mode), groups);
    }

    static BridgeProviderWebRequest fromResult(Object raw) {
        try {
            JSONObject result = raw instanceof JSONObject ? (JSONObject) raw : raw instanceof String ? new JSONObject((String) raw) : null;
            return result == null ? null : parse(result.optJSONObject("web"));
        } catch (Exception ignored) { return null; }
    }

    static BridgeProviderWebRequest forURL(String url) {
        return validURL(url) ? new BridgeProviderWebRequest(url, false, new ArrayList<>()) : null;
    }

    List<Map<String, String>> snapshot(Function<String, String> reader) {
        List<Map<String, String>> result = new ArrayList<>();
        for (Group group : groups) result.add(values(reader.apply(group.url)));
        return result;
    }

    boolean complete(String page, Function<String, String> reader, List<Map<String, String>> initial) {
        if (initial == null || initial.size() != groups.size()) return false;
        for (int i = 0; i < groups.size(); i++) {
            Group group = groups.get(i);
            if (!sameOrigin(group.url, page)) continue;
            Map<String, String> current = values(reader.apply(group.url));
            boolean ready = true, changed = false;
            for (String key : group.keys) {
                String value = current.getOrDefault(key, "");
                ready &= !value.isEmpty();
                changed |= !value.equals(initial.get(i).getOrDefault(key, ""));
            }
            if (ready && changed) return true;
        }
        return false;
    }

    static boolean validURL(String value) {
        if (value == null || value.length() > 8192 || !BridgeConfigurationWebView.isWebURL(value)) return false;
        return HttpUrl.parse(value) != null;
    }

    private static boolean sameOrigin(String left, String right) {
        HttpUrl a = HttpUrl.parse(left), b = right == null ? null : HttpUrl.parse(right);
        return a != null && b != null && a.scheme().equals(b.scheme()) && a.host().equals(b.host()) && a.port() == b.port();
    }

    private static boolean validKey(String key) {
        if (key.isEmpty() || key.length() > 4096 || BridgeConfigurationProxy.COOKIE.equals(key)) return false;
        for (int i = 0; i < key.length(); i++) {
            char c = key.charAt(i);
            if (c <= 0x20 || c >= 0x7f || "()<>@,;:\\\"/[]?={}".indexOf(c) >= 0) return false;
        }
        return true;
    }

    private static Map<String, String> values(String header) {
        Map<String, String> result = new LinkedHashMap<>();
        if (header != null) for (String item : header.split(";")) {
            int equals = item.indexOf('=');
            if (equals > 0) result.put(item.substring(0, equals).trim(), item.substring(equals + 1).trim());
        }
        return result;
    }

    static final class Group {
        final String url;
        final List<String> keys;
        private Group(String url, List<String> keys) { this.url = url; this.keys = Collections.unmodifiableList(keys); }
    }
}
