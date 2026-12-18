package com.okvideomac.dexbridge;

import java.util.LinkedHashMap;
import java.util.Map;
import org.junit.Test;
import static org.junit.Assert.*;

public class BridgePlaybackHeadersTest {
    private void collect(Object value, Map<String, String> headers) throws Exception {
        java.lang.reflect.Method method = BridgeMediaSessionRegistry.class.getDeclaredMethod("collectHeaders", Object.class, Map.class);
        method.setAccessible(true); method.invoke(null, value, headers);
    }
    @Test public void encodedObjectKeepsAuthorizationAndResultPrecedence() throws Exception {
        Map<String, String> headers = new LinkedHashMap<>(); headers.put("User-Agent", "site-agent"); headers.put("Cookie", "old=fixture");
        collect("{\"user-agent\":\"fixture-agent\",\"cookie\":\"session=fixture\",\"Referer\":\"https://example.invalid/\"}", headers);
        assertEquals(3, headers.size());
        assertFalse(headers.containsKey("Cookie")); assertFalse(headers.containsKey("User-Agent"));
        assertEquals("session=fixture", headers.get("cookie")); assertEquals("fixture-agent", headers.get("user-agent"));
        assertEquals("https://example.invalid/", headers.get("Referer"));
    }
    @Test public void malformedAndNonObjectHeadersDoNotOverwriteExistingHeaders() throws Exception {
        Map<String, String> headers = new LinkedHashMap<>(); headers.put("Cookie", "existing=fixture");
        for (Object value : new Object[]{null, 42, "broken", "[]", "null", "42", "{\"Cookie\":null,\"nested\":{\"secret\":true}}", "{\"Cookie\":\"changed\"} garbage"}) collect(value, headers);
        assertEquals(Map.of("Cookie", "existing=fixture"), headers);
    }
    @Test public void encodedHeaderCannotInjectFramingOrNewlines() throws Exception {
        Map<String, String> headers = new LinkedHashMap<>();
        collect("{\" Host \":\"example.invalid\",\"Content-Length\":\"99\",\"Connection\":\"close\",\"Transfer-Encoding\":\"chunked\",\"Cookie\":\"x\\r\\nInjected: y\",\"X-Test\":\"fixture\"}", headers);
        assertEquals(Map.of("X-Test", "fixture"), headers);
    }
}
