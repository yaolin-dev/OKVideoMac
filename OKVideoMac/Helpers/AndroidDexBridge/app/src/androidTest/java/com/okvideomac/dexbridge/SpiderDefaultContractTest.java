package com.okvideomac.dexbridge;

import com.github.catvod.crawler.Spider;
import java.io.InputStream;
import java.util.Collections;
import java.util.HashMap;
import junit.framework.TestCase;
import org.json.JSONObject;

public final class SpiderDefaultContractTest extends TestCase {
    public void testDefaultMethodsReturnValidEmptyContracts() throws Exception {
        try (Spider spider = new Spider() {}) {
            assertEquals(0, new JSONObject(spider.homeContent(true)).getJSONArray("class").length());
            for (String result : new String[]{spider.homeVideoContent(),
                    spider.categoryContent("a", "1", true, new HashMap<>()),
                    spider.detailContent(Collections.singletonList("id")),
                    spider.searchContent("query", false), spider.searchContent("query", false, "2")}) {
                assertEquals(0, new JSONObject(result).getJSONArray("list").length());
            }
            assertEquals(0, new JSONObject(spider.action("action")).length());
            assertEquals(0, new JSONObject(spider.playerContent("flag", "id", Collections.emptyList())).length());
            Object[] proxy = spider.proxy(Collections.emptyMap());
            assertEquals(404, proxy[0]);
            try (InputStream body = (InputStream) proxy[2]) { assertEquals(-1, body.read()); }
        }
    }
    public void testTwoArgumentSearchCallsOnlyThreeArgumentOverride() throws Exception {
        try (Spider spider = new Spider() {
            @Override public String searchContent(String key, boolean quick, String page) {
                return key + ":" + quick + ":" + page;
            }
        }) {
            assertEquals("query:false:1", spider.searchContent("query", false));
            assertEquals("query:true:3", spider.searchContent("query", true, "3"));
        }
    }
    public void testLegacyTwoArgumentOverrideIsStillDispatched() throws Exception {
        try (Spider spider = new Spider() {
            @Override public String searchContent(String key, boolean quick) { return "legacy"; }
        }) { assertEquals("legacy", spider.searchContent("query", false)); }
    }
}
