package com.okvideomac.dexbridge;

import androidx.test.platform.app.InstrumentationRegistry;
import com.fongmi.quickjs.host.Host;
import com.fongmi.quickjs.utils.Module;
import com.github.catvod.utils.Js;
import com.github.catvod.utils.RuntimeModule;
import junit.framework.TestCase;
import org.json.JSONObject;
import java.io.InputStream;
import java.io.ByteArrayOutputStream;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/** Real JNI engine tests. Fixtures do not call external providers or use accounts. */
public final class FongMiQuickJSRuntimeTest extends TestCase {
    public void testUriHelpersPreserveNamesAndNormalizeSchemeAndHost() {
        String url="HTTPS://EXAMPLE.INVALID/a/%E4%B8%AD%E6%96%87.js?x=1#section";
        assertEquals("https",com.github.catvod.utils.UriUtil.scheme(url));
        assertEquals("example.invalid",com.github.catvod.utils.UriUtil.host(url));
        assertEquals("中文.js",com.github.catvod.utils.UriUtil.path(url));
        assertEquals("中文.js",com.github.catvod.utils.UriUtil.getName(url));
        assertEquals("https://example.invalid/a",com.github.catvod.utils.UriUtil.stripQueryAndFragment("https://example.invalid/a#section?x=1"));
        assertEquals("file",com.github.catvod.utils.UriUtil.uri("/tmp/module.js").getScheme());
        assertEquals("",com.github.catvod.utils.UriUtil.host((String)null));
    }

    public void testPemRsaParsingAgainstPlatformCipher() throws Exception {
        java.security.KeyPairGenerator generator=java.security.KeyPairGenerator.getInstance("RSA");
        generator.initialize(2048);
        java.security.KeyPair pair=generator.generateKeyPair();
        String message="中文 RSA 😀";
        String encrypted=com.github.catvod.utils.Crypto.rsa("RSA/PKCS1",true,true,message,false,
                pem("PUBLIC",pair.getPublic().getEncoded()),true);
        assertFalse(encrypted.isEmpty());
        javax.crypto.Cipher cipher=javax.crypto.Cipher.getInstance("RSA/ECB/PKCS1Padding");
        cipher.init(javax.crypto.Cipher.DECRYPT_MODE,pair.getPrivate());
        assertEquals(message,new String(cipher.doFinal(java.util.Base64.getDecoder().decode(encrypted)),java.nio.charset.StandardCharsets.UTF_8));
        assertEquals(message,com.github.catvod.utils.Crypto.rsa("RSA/PKCS1",false,false,encrypted,true,
                pem("PRIVATE",pair.getPrivate().getEncoded()),false));
    }

    private static String pem(String type,byte[] encoded) {
        return "-----BEGIN "+type+" KEY-----\n"+java.util.Base64.getEncoder().encodeToString(encoded)+"\n-----END "+type+" KEY-----";
    }

    public void testBundledEngineEvaluatesGlobalsAndMd5() throws Exception {
        assertFalse(RuntimeModule.QUICKJS.isExternal());
        RuntimeModule.QUICKJS.entry(com.github.catvod.runtime.QuickJsRuntime.class).check();
        try (Js js = new Js()) {
            JSONObject result = new JSONObject(js.eval("({answer:n*7,hash:md5X('abc')})", "{\"globals\":{\"n\":6}}"));
            assertEquals(42, result.getInt("answer"));
            assertEquals("900150983cd24fb0d6963f7d28e17f72", result.getString("hash"));
        }
    }

    public void testEvaluationRejectsNonJsonAndEnforcesTimeout() throws Exception {
        try (Js js = new Js()) {
            for (String source : new String[]{"undefined", "Promise.resolve(1)", "({nested:Promise.resolve(1)})"}) {
                try { js.eval(source); fail("Expected non-JSON rejection: " + source); }
                catch (Exception expected) { assertNotNull(expected.getMessage()); }
            }
            long start = System.nanoTime();
            try { js.eval("while(true){}", "{\"timeout\":30}"); fail("Expected timeout"); }
            catch (Exception expected) { assertTrue(TimeUnit.NANOSECONDS.toSeconds(System.nanoTime()-start) < 5); }
            assertEquals("42", js.eval("6*7"));
        }
    }

    public void testClosingOwnerCancelsPendingEvaluation() throws Exception {
        Js js = new Js();
        CompletableFuture<String> pending = js.evalAsync("while(true){}", "{\"timeout\":30000}");
        js.close();
        assertTrue(pending.isCancelled());
        try { js.eval("1"); fail("Closed owner must reject work"); }
        catch (IllegalStateException expected) { }
        try (Js next = new Js()) { assertEquals("2", next.eval("1+1")); }
    }

    public void testNewSpiderModulePreservesSiteKeyAndIsolatesLocalStorage() throws Exception {
        String scope = UUID.randomUUID().toString();
        String source = "import {Spider,local,md5X} from 'catvod'; export default class extends Spider { " +
                "action(value) { if(value) local.set('value',value); return {value:local.get('value'),site:this.siteKey,hash:md5X('abc')}; }}";
        com.fongmi.quickjs.crawler.Spider first = spider(scope+"/configuration-A", source);
        com.fongmi.quickjs.crawler.Spider other = spider(scope+"/configuration-B", source);
        try {
            assertEquals("alpha", new JSONObject(first.action("alpha")).getString("value"));
            JSONObject separate = new JSONObject(other.action(""));
            assertTrue(separate.isNull("value"));
            assertEquals("same-site", separate.getString("site"));
        } finally { first.close(); first.destroy(); other.close(); other.destroy(); }
        com.fongmi.quickjs.crawler.Spider reopened = spider(scope+"/configuration-A", source);
        try { assertEquals("alpha", new JSONObject(reopened.action("")).getString("value")); }
        finally { reopened.close(); reopened.destroy(); }
    }

    public void testProxyStreamsBeyondFormerEightMegabyteLimit() throws Exception {
        String source = "import {Spider,net} from 'catvod'; export default class extends Spider { async proxy(){" +
                "async function* body(){for(let i=0;i<145;i++) yield new Uint8Array(65536).fill(i%251);}" +
                "const response=await net.stream(body()); return [200,'application/octet-stream',response.stream,{'X-Fixture':'stream'}]; }}";
        com.fongmi.quickjs.crawler.Spider spider = spider(UUID.randomUUID().toString(),source);
        try {
            Object[] response = spider.proxy(Map.of());
            assertEquals(200, response[0]);
            long total=0;
            try (InputStream body = (InputStream) response[2]) {
                byte[] block=new byte[32768]; int count;
                while((count=body.read(block))!=-1) {
                    for(int i=0;i<count;i++) assertEquals((int)(((total+i)/65536)%251),block[i]&255);
                    total+=count;
                }
            }
            assertEquals(145L*65536,total);
        } finally { spider.close(); spider.destroy(); }
    }

    private com.fongmi.quickjs.crawler.Spider spider(String scope, String source) throws Exception {
        String api="https://fixture.invalid/spider.js";
        Module module=new Module(){ @Override public String load(String name) { return name.equals(api)?source:super.load(name); } };
        Host host=new Host(){
            @Override public String storageScope(String siteKey){return scope;}
            @Override public long getCallTimeout(){return 15000;}
        };
        com.fongmi.quickjs.crawler.Spider spider=new com.fongmi.quickjs.crawler.Spider(api,null,host,module);
        spider.siteKey="same-site";
        try { spider.init(InstrumentationRegistry.getInstrumentation().getTargetContext(),"{}"); return spider; }
        catch(Exception|Error error){spider.close();spider.destroy();throw error;}
    }
}
