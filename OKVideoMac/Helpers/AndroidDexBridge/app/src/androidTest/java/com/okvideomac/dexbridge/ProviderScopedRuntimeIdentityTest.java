package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.crawler.Spider;
import junit.framework.TestCase;
import org.json.JSONObject;
import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.lang.reflect.Field;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;

public final class ProviderScopedRuntimeIdentityTest extends TestCase {
    private JSONObject payload(String configuration, String ext) throws Exception {
        return new JSONObject().put("configurationID", configuration).put("providerOwnerID", configuration)
                .put("siteKey", "same-site").put("api", "csp_Fixture").put("ext", ext)
                .put("jarURL", "https://fixture.invalid/runtime.jar");
    }
    public void testCapabilitiesCapture208InitializationIdentity() throws Exception {
        String configuration = UUID.randomUUID().toString(), artifact = configuration + "|https://fixture.invalid/runtime.jar";
        JSONObject first = payload(configuration, "alpha"), second = payload(configuration, "beta");
        BridgeProviderOwnerRegistry.Binding a = BridgeProviderOwnerRegistry.bind(first, artifact);
        BridgeProviderOwnerRegistry.Binding b = BridgeProviderOwnerRegistry.bind(second, artifact);
        assertEquals(DexSpiderRegistry.spiderKey(first, "same-site"), a.instanceKey);
        assertEquals(DexSpiderRegistry.spiderKey(second, "same-site"), b.instanceKey);
        assertFalse(a.sameOwner(b));
        assertTrue(a.sameOwner(BridgeProviderOwnerRegistry.bind(new JSONObject(first.toString()), artifact)));
    }
    public void testAnInteractionCannotChangeProviderInitialization() throws Exception {
        String configuration = UUID.randomUUID().toString(), interaction = UUID.randomUUID().toString();
        JSONObject first = payload(configuration, "alpha").put("interactionID", interaction);
        try {
            BridgeProviderOwnerRegistry.bind(first, "artifact");
            try { BridgeProviderOwnerRegistry.bind(new JSONObject(first.toString()).put("ext", "beta"), "artifact"); fail("changed instance accepted"); }
            catch (IllegalStateException expected) { assertTrue(expected.getMessage().contains("initialization")); }
            assertEquals(DexSpiderRegistry.spiderKey(first, "same-site"), BridgeProviderOwnerRegistry.binding(interaction).instanceKey);
        } finally { BridgeProviderOwnerRegistry.releaseInteraction(interaction); }
    }
    @SuppressWarnings("unchecked")
    public void testProxyRoutesToExactInstanceAfterExtChanges() throws Exception {
        DexSpiderRegistry registry = DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext());
        Field field = DexSpiderRegistry.class.getDeclaredField("spiders"); field.setAccessible(true);
        Map<String, Spider> spiders = (Map<String, Spider>) field.get(registry);
        String configuration = UUID.randomUUID().toString(), artifact = configuration + "|https://fixture.invalid/runtime.jar";
        JSONObject first = payload(configuration, "alpha"), second = payload(configuration, "beta");
        String a = DexSpiderRegistry.spiderKey(first, "same-site"), b = DexSpiderRegistry.spiderKey(second, "same-site");
        spiders.put(a, stub("alpha")); spiders.put(b, stub("beta"));
        Map<String, String> params = new HashMap<>(); params.put("do", "jar"); params.put("siteKey", "same-site");
        try {
            for (JSONObject value : new JSONObject[]{first, second, first}) {
                Object[] response = registry.proxy(BridgeProviderOwnerRegistry.bind(value, artifact), params);
                assertNotNull(response);
                try (InputStream body = (InputStream) response[2]) {
                    assertEquals(value.getString("ext"), new String(body.readAllBytes(), StandardCharsets.UTF_8));
                }
            }
        } finally { spiders.remove(a); spiders.remove(b); }
    }
    private Spider stub(String label) {
        return new Spider() {
            @Override public Object[] proxy(Map<String, String> values) {
                return new Object[]{200, "text/plain", new ByteArrayInputStream(label.getBytes(StandardCharsets.UTF_8))};
            }
        };
    }
}
