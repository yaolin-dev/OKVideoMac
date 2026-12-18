package com.okvideomac.dexbridge;

import java.lang.reflect.InvocationTargetException;
import org.junit.Test;
import static org.junit.Assert.*;

public class BridgeProxyFailureTest {
    @Test public void preservesReflectionCauseAndProtocolFailureWithoutProviderText() {
        String value = BridgeProxyFailure.diagnostic(new BridgeProxyFailure("jarInvocation",
                new InvocationTargetException(new Exception("response code: 403"))));
        assertTrue(value.contains("jarInvocation"));
        assertTrue(value.contains("InvocationTargetException"));
        assertTrue(value.contains("upstreamHTTP=403"));
        assertTrue(BridgeProxyFailure.diagnostic(new Exception("missing response header: Content-Range")).contains("missingContentRange"));
    }
    @Test public void rejectsCredentialsAndProviderIdentityEvenInHeaderErrors() {
        String secret = "https://private.invalid/video?token=secret Cookie: account-secret";
        Exception error = new Exception("invalid Range: " + secret);
        error.setStackTrace(new StackTraceElement[]{new StackTraceElement("private.Provider", "secretMethod", "secretFile", 7)});
        String value = BridgeProxyFailure.diagnostic(error);
        assertTrue(value.contains("invalidRange"));
        assertFalse(value.contains("secret"));
        assertFalse(value.contains("private"));
        assertFalse(BridgeProxyFailure.diagnostic(new Exception(secret)).contains("https"));
        assertFalse(BridgeProxyFailure.diagnostic(new Exception("response code: 403 " + secret)).contains("upstreamHTTP"));
    }
    @Test public void boundsCyclicAndDeepCauses() {
        Exception a = new Exception("a"), b = new Exception("b");
        a.initCause(b); b.initCause(a);
        assertTrue(BridgeProxyFailure.diagnostic(a).length() < 1000);
        Throwable deep = new Exception("secret");
        for (int i = 0; i < 50; i++) deep = new RuntimeException("secret", deep);
        assertTrue(BridgeProxyFailure.diagnostic(deep).length() < 3000);
    }
    public static Object[] working(java.util.Map<String, String> params) {
        return new Object[]{206, "video/mp4", new java.io.ByteArrayInputStream(new byte[]{1, 2, 3})};
    }
    public static Object[] failing(java.util.Map<String, String> params) throws Exception {
        throw new Exception("missing response header: Content-Length");
    }
    public static Object[] empty(java.util.Map<String, String> params) { return null; }
    private Object call(String method) throws Exception {
        java.lang.reflect.Method target = method == null ? null : getClass().getMethod(method, java.util.Map.class);
        java.lang.reflect.Method invoke = DexSpiderRegistry.class.getDeclaredMethod("invokeProxy", java.lang.reflect.Method.class, java.util.Map.class);
        invoke.setAccessible(true);
        try { return invoke.invoke(null, target, java.util.Collections.emptyMap()); }
        catch (InvocationTargetException error) {
            if (error.getCause() instanceof RuntimeException) throw (RuntimeException) error.getCause();
            throw error;
        }
    }
    @Test public void normalProxyStillReturnsUnchangedMediaTuple() throws Exception {
        Object[] result = (Object[]) call("working");
        assertEquals(206, result[0]);
        assertEquals("video/mp4", result[1]);
        try (java.io.InputStream stream = (java.io.InputStream) result[2]) { assertArrayEquals(new byte[]{1, 2, 3}, stream.readAllBytes()); }
    }
    @Test public void actualReflectionRetainsOriginalException() throws Exception {
        try { call("failing"); fail("exception was swallowed"); }
        catch (BridgeProxyFailure error) {
            assertTrue(BridgeProxyFailure.diagnostic(error).contains("missingContentLength"));
            assertEquals("missing response header: Content-Length", error.getCause().getCause().getMessage());
        }
    }
    @Test public void missingMethodAndNullResponseAreDistinct() throws Exception {
        for (String method : new String[]{null, "empty"}) {
            try { call(method); fail("invalid proxy result accepted"); }
            catch (BridgeProxyFailure error) { assertEquals(method == null ? "proxyNotRegistered" : "nullResponse", error.stage); }
        }
    }

}
