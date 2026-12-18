package com.okvideomac.dexbridge;

import org.json.JSONObject;
import okhttp3.HttpUrl;
import java.nio.charset.StandardCharsets;

/** Pins the inspected root bytes while allowing FongMi's lazy Python imports. */
final class BridgePythonDescriptor {
    final String rootURL, sha256, identity;

    BridgePythonDescriptor(JSONObject object) throws Exception {
        if (object == null || object.getInt("schema") != 1) throw new IllegalArgumentException("Unsupported Python descriptor");
        rootURL = httpURL(object.getString("rootURL"));
        sha256 = object.getString("sha256");
        if (!sha256.matches("[0-9a-f]{64}")) throw new IllegalArgumentException("Invalid Python source identity");
        identity = BridgeJavaScriptDescriptor.sha256((rootURL + '\0' + sha256).getBytes(StandardCharsets.UTF_8));
    }

    static String httpURL(String value) {
        if (HttpUrl.parse(value) == null || !(value.startsWith("http://") || value.startsWith("https://"))) {
            throw new IllegalArgumentException("Python sources require HTTP/HTTPS");
        }
        return value;
    }
}
