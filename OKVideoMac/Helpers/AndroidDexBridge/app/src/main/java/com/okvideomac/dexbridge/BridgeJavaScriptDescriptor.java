package com.okvideomac.dexbridge;

import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Collections;
import java.util.Map;
import java.util.TreeMap;
import okhttp3.HttpUrl;

/** Source identities inspected by macOS, without executing provider code. */
final class BridgeJavaScriptDescriptor {
    final String rootURL;
    final Map<String, String> hashes;
    final String identity;

    BridgeJavaScriptDescriptor(JSONObject object) throws Exception {
        if (object == null || object.getInt("schema") != 1) throw new IllegalArgumentException("Unsupported JavaScript descriptor");
        rootURL = httpURL(object.getString("rootURL"));
        JSONArray modules = object.getJSONArray("modules");
        if (modules.length() < 1 || modules.length() > 64) throw new IllegalArgumentException("Invalid JavaScript module count");
        TreeMap<String, String> entries = new TreeMap<>();
        for (int i = 0; i < modules.length(); i++) {
            JSONObject module = modules.getJSONObject(i);
            String url = httpURL(module.getString("url"));
            String digest = module.getString("sha256");
            if (!digest.matches("[0-9a-f]{64}") || entries.put(url, digest) != null) {
                throw new IllegalArgumentException("Invalid or duplicate JavaScript module identity");
            }
        }
        if (!entries.containsKey(rootURL)) throw new IllegalArgumentException("JavaScript root must be pinned");
        hashes = Collections.unmodifiableMap(entries);
        StringBuilder canonical = new StringBuilder(rootURL);
        entries.forEach((url, digest) -> canonical.append('\0').append(url).append('\0').append(digest));
        identity = sha256(canonical.toString().getBytes(StandardCharsets.UTF_8));
    }

    static String httpURL(String value) {
        HttpUrl parsed = HttpUrl.parse(value);
        if (parsed == null || !(value.startsWith("http://") || value.startsWith("https://"))) {
            throw new IllegalArgumentException("JavaScript modules require HTTP/HTTPS");
        }
        return value;
    }

    static String sha256(byte[] bytes) {
        try {
            StringBuilder value = new StringBuilder();
            for (byte item : MessageDigest.getInstance("SHA-256").digest(bytes)) {
                value.append(Character.forDigit((item & 255) >>> 4, 16));
                value.append(Character.forDigit(item & 15, 16));
            }
            return value.toString();
        } catch (java.security.NoSuchAlgorithmException impossible) { throw new AssertionError(impossible); }
    }
}
