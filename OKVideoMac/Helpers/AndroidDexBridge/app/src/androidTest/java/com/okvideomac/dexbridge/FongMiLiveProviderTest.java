package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.crawler.Spider;
import junit.framework.TestCase;
import org.json.JSONArray;
import org.json.JSONObject;
import java.lang.reflect.Field;
import java.util.Map;
import java.util.UUID;

public final class FongMiLiveProviderTest extends TestCase {
    @SuppressWarnings("unchecked")
    public void testJavaLiveDocumentsAndOpaqueArgumentsRemainComplete() throws Exception {
        DexSpiderRegistry registry = DexSpiderRegistry.get(InstrumentationRegistry.getInstrumentation().getTargetContext());
        String id = UUID.randomUUID().toString(), jar = "https://fixture.invalid/" + id + ".jar";
        Field field = DexSpiderRegistry.class.getDeclaredField("spiders");
        field.setAccessible(true);
        Map<String, Spider> spiders = (Map<String, Spider>) field.get(registry);
        String key = DexSpiderRegistry.spiderKey(new JSONObject().put("configurationID", id).put("jarURL", jar).put("api", "csp_Fixture"), "fixture");
        String[] value = {null};
        spiders.put(key, new Spider() {
            @Override public String liveContent(String url) {
                assertEquals("opaque/a?中文&x=2", url);
                return value[0];
            }
        });
        JSONObject request = new JSONObject().put("configurationID", id).put("providerOwnerID", id)
                .put("jarURL", jar).put("siteKey", "fixture").put("api", "csp_Fixture")
                .put("method", "live").put("arguments", new JSONArray().put("opaque/a?中文&x=2"));
        try {
            for (String document : new String[]{null, "", "国内,#genre#\n一,https://media.invalid/one\n二,https://media.invalid/two",
                    "#EXTM3U\n#EXTINF:-1,频道\nhttps://media.invalid/live\n", "[{\"name\":\"Live\",\"channel\":[]}]"}) {
                value[0] = document;
                assertEquals(document == null ? "" : document, registry.invoke(request));
            }
        } finally {
            registry.invoke(new JSONObject(request.toString()).put("method", "destroy"));
            spiders.remove(key);
        }
    }
}
