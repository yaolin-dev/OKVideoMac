package com.okvideomac.dexbridge;
import org.junit.Test;
import java.util.LinkedHashMap;
import java.util.HashMap;
import java.util.Map;
import static org.junit.Assert.*;

public class FongMiProtocolCompatibilityTest {
    @Test public void customSpiderVideoChecksControlExtensionlessCandidates() throws Exception {
        com.github.catvod.crawler.Spider spider = new com.github.catvod.crawler.Spider() {
            @Override public boolean manualVideoCheck() { return true; }
            @Override public boolean isVideoFormat(String url) { return url.endsWith("/opaque-stream"); }
        };
        assertTrue(DexSpiderRegistry.invokeVideoCheck(spider, "sniffer", ""));
        assertTrue(DexSpiderRegistry.invokeVideoCheck(spider, "isVideo", "https://fixture.test/opaque-stream"));
        assertFalse(DexSpiderRegistry.invokeVideoCheck(spider, "isVideo", "https://fixture.test/advert.mp4"));
        assertFalse(DexSpiderRegistry.invokeVideoCheck(new com.github.catvod.crawler.Spider() {}, "sniffer", ""));
    }
    @Test public void jsonAndMixReceiveTheExactFongMiSignatures() throws Exception {
        LinkedHashMap<String, String> json = new LinkedHashMap<>();
        json.put("json", "https://parser.test/?url=");
        LinkedHashMap<String, HashMap<String, String>> mix = new LinkedHashMap<>();
        HashMap<String, String> web = new HashMap<>(); web.put("type", "0"); mix.put("web", web);
        ClassLoader loader = getClass().getClassLoader();
        assertEquals("https://parser.test/?url=|input", JarParserInvoker.invoke(loader, 2, "CompatibilityFixture", "name", "flag", "input", json, mix));
        assertEquals("name|flag|input|0", JarParserInvoker.invoke(loader, 3, "CompatibilityFixture", "name", "flag", "input", json, mix));
    }
    @Test public void missingParserFailsClearly() throws Exception {
        try {
            JarParserInvoker.invoke(getClass().getClassLoader(), 3, "Missing", "n", "f", "u", new LinkedHashMap<>(), new LinkedHashMap<>());
            fail();
        } catch (IllegalStateException error) { assertEquals("PARSER_CLASS_MISSING: Missing", error.getMessage()); }
    }
    @Test public void danmakuTemplatesPreserveUnicodeAndDelimiters() throws Exception {
        Map<String, String> result = DanmakuProxyRequest.parameters("http://127.0.0.1:9978/proxy?do=danmaku&name=%7Bname%7D&episode=%7Bepisode%7D", "作品&A+", "第2集");
        assertEquals("作品&A+", result.get("name")); assertEquals("第2集", result.get("episode"));
        assertEquals("3", DanmakuProxyRequest.parameters("http://127.0.0.1:9978/proxy?do=danmaku", "name", "3").get("episode"));
    }
    @Test public void danmakuCannotCallArbitraryProxyActionsOrHosts() throws Exception {
        for (String url : new String[]{"http://127.0.0.1:9978/proxy?do=login", "https://example.test/proxy?do=danmaku", "http://127.0.0.1:80/proxy?do=danmaku"}) {
            try { DanmakuProxyRequest.parameters(url, "name", "2"); fail(url); }
            catch (IllegalArgumentException expected) { }
        }
    }
}
