package com.okvideomac.dexbridge;

import junit.framework.TestCase;
import java.util.Map;

public final class FongMiWebRequestTest extends TestCase {
    public void testModesDefaultsAndCookieValuesWithEquals() {
        var request = BridgeProviderWebRequest.parse("{\"url\":\"https://example.invalid/login\",\"mode\":\"view\",\"cookie\":[{\"keys\":[\"session\",\"user\"]}]}");
        assertNotNull(request); assertTrue(request.view);
        var initial = request.snapshot(url -> "session=before; user=one");
        assertFalse(request.complete(request.url, url -> "session=before; user=one", initial));
        assertFalse(request.complete(request.url, url -> "session=after", initial));
        assertTrue(request.complete(request.url, url -> "session=after==; user=one", initial));
    }

    public void testAnyGroupRequiresExactOriginAndChangedCompleteValues() {
        var request = BridgeProviderWebRequest.parse("{\"url\":\"https://a.invalid/\",\"cookie\":[{\"keys\":[\"a\"]},{\"url\":\"https://b.invalid:8443/login\",\"keys\":[\"b\"]}]}");
        assertNotNull(request);
        var initial = request.snapshot(url -> "");
        assertTrue(request.complete("https://b.invalid:8443/next", url -> "b=ok", initial));
        for (String page : new String[]{"https://b.invalid/next", "http://b.invalid:8443/", "https://sub.b.invalid:8443/", "https://a.invalid/"}) {
            assertFalse(page, request.complete(page, url -> "b=ok", initial));
        }
    }

    public void testMalformedAndUnsupportedRequestsAreRejected() {
        for (String json : new String[]{"{}", "[]", "{\"url\":1}", "{\"url\":\"file:///tmp/file\"}",
                "{\"url\":\"https://user:secret@example.invalid/\"}", "{\"url\":\"https://a.invalid/\",\"mode\":\"external\"}",
                "{\"url\":\"https://a.invalid/\",\"cookie\":{}}", "{\"url\":\"https://a.invalid/\",\"cookie\":[null]}",
                "{\"url\":\"https://a.invalid/\",\"cookie\":[{\"keys\":[]}]}", "{\"url\":\"https://a.invalid/\",\"cookie\":[{\"keys\":[\"bad=name\"]}]}",
                "{\"url\":\"https://a.invalid/\",\"cookie\":[{\"keys\":[\"OKVideoConfigSession\"]}]}"}) {
            assertNull(json, BridgeProviderWebRequest.parse(json));
        }
        assertNotNull(BridgeProviderWebRequest.parse("{\"url\":\"http://127.0.0.1:9978/proxy\",\"mode\":null,\"cookie\":null}"));
    }

    public void testResultWebIsExplicitAndBounded() throws Exception {
        assertNull(BridgeProviderWebRequest.fromResult("{\"content\":\"https://a.invalid/\"}"));
        assertNull(BridgeProviderWebRequest.fromResult("{\"web\":\"https://a.invalid/\"}"));
        assertNotNull(BridgeProviderWebRequest.fromResult("{\"web\":{\"url\":\"https://a.invalid/\"}}"));
        org.json.JSONObject object = new org.json.JSONObject().put("url", "https://a.invalid/");
        org.json.JSONArray groups = new org.json.JSONArray();
        for (int i = 0; i < 65; i++) groups.put(new org.json.JSONObject().put("keys", new org.json.JSONArray().put("session")));
        object.put("cookie", groups);
        assertNull(BridgeProviderWebRequest.parse(object));
    }
}
