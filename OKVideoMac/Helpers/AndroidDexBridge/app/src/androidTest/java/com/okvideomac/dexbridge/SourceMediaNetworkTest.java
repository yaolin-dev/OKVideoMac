package com.okvideomac.dexbridge;
import androidx.test.platform.app.InstrumentationRegistry;
import android.content.Context;
import org.junit.*;
import static org.junit.Assert.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.*;
import org.json.*;
import okhttp3.*;

public final class SourceMediaNetworkTest {
    private final Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();
    private final OkHttpClient local=new OkHttpClient.Builder().proxy(Proxy.NO_PROXY).followRedirects(false).readTimeout(8,java.util.concurrent.TimeUnit.SECONDS).build();
    private final List<String> tokens=new ArrayList<>();
    @Before public void start() throws Exception { BridgeServer.start(context); }
    @After public void cleanup() throws Exception {
        for(String token:tokens)SourceNetworkRelay.remove(token);
        try(ConfigurationHostPolicy.Lease lease=DexSpiderRegistry.get(context).acquireSourceNetwork("media-network-reset",Collections.emptyList(),ConfigurationNetworkPolicy.SYSTEM)){}
    }
    private String prepare(String url, JSONObject headers, JSONObject policy, String... hosts) throws Exception {
        String token=SourceNetworkRelay.create(context,new JSONObject().put("configurationID",UUID.randomUUID().toString()).put("hosts",new JSONArray(Arrays.asList(hosts))).put("networkPolicy",policy));tokens.add(token);
        JSONObject body=new JSONObject().put("url",url).put("headers",headers).put("sourceNetworkToken",token)
            .put("policy",SourceNetworkRelay.encode("{\"version\":1,\"enabled\":false}"));
        try(Response response=local.newCall(new Request.Builder().url("http://127.0.0.1:9978/v1/media-network")
                .post(RequestBody.create(body.toString(),MediaType.get("application/json"))).build()).execute()){
            assertEquals(200,response.code());return "http://127.0.0.1:9978"+new JSONObject(response.body().string()).getString("path");
        }
    }
    private JSONObject policy(String value) throws Exception {
        return new JSONObject().put("headers",new JSONArray().put(new JSONObject().put("host","fixture.invalid").put("header",new JSONObject().put("X-Policy",value))));
    }
    private List<String> children(String text) {
        Matcher matcher=Pattern.compile("/proxy/media/[a-f0-9-]+/hls/[a-f0-9-]+").matcher(text);List<String> found=new ArrayList<>();while(matcher.find())found.add("http://127.0.0.1:9978"+matcher.group());return found;
    }
    @Test public void hlsRedirectTracksKeysAndRangeUseCapturedPolicy() throws Exception {
        try(NetworkFixtureServer cross=new NetworkFixtureServer(r->NetworkFixtureServer.Reply.text("key"));
            NetworkFixtureServer server=new NetworkFixtureServer(r->{
                if(r.path.equals("/start"))return NetworkFixtureServer.Reply.redirect(302,"/final/main.m3u8");
                if(r.path.equals("/final/main.m3u8"))return NetworkFixtureServer.Reply.text("#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI=\"sub.vtt\"\n#EXT-X-KEY:METHOD=AES-128,URI=\"http://cross.invalid:"+cross.port()+"/key\"\n#EXTINF:2,\nseg.mp4\n");
                if(r.path.equals("/final/seg.mp4"))return new NetworkFixtureServer.Reply(206,Map.of("Content-Range","bytes 2-4/10","Content-Type","video/mp4"),"CDE".getBytes(StandardCharsets.UTF_8));
                return NetworkFixtureServer.Reply.text("WEBVTT\n");
            })){
            String media=prepare("http://fixture.invalid:"+server.port()+"/start",new JSONObject().put("Authorization","Bearer fixture").put("Cookie","private=fixture"),policy("captured"),"fixture.invalid=127.0.0.1","cross.invalid=127.0.0.1");
            List<String> children;
            try(Response response=local.newCall(new Request.Builder().url(media).build()).execute()){
                assertEquals(200,response.code());String body=response.body().string();assertTrue(response.header("Content-Type").contains("mpegurl"));children=children(body);assertEquals(3,children.size());assertFalse(body.contains("cross.invalid"));
            }
            server.take();server.take();
            for(int i=0;i<3;i++)try(Response response=local.newCall(new Request.Builder().url(children.get(i)).header("Range","bytes=2-4").build()).execute()){
                assertEquals(i==2?206:200,response.code());if(i==2){assertEquals("bytes 2-4/10",response.header("Content-Range"));assertEquals("CDE",response.body().string());}
            }
            NetworkFixtureServer.Received sub=server.take(),segment=server.take(),key=cross.take();
            assertEquals("/final/sub.vtt",sub.path);assertEquals("/final/seg.mp4",segment.path);assertEquals("captured",segment.headers.get("x-policy"));assertEquals("bytes=2-4",segment.headers.get("range"));
            assertEquals("Bearer fixture",segment.headers.get("authorization"));assertNull(key.headers.get("authorization"));assertNull(key.headers.get("cookie"));assertNull(key.headers.get("x-policy"));
        }
    }
    @Test public void mediaRedirectUsesInheritedProxyAndPreservesStatusAndByteIdentity() throws Exception {
        try(NetworkFixtureServer proxy=new NetworkFixtureServer(r->r.path.contains("/start")?NetworkFixtureServer.Reply.redirect(302,"http://cdn.invalid/media"):
            new NetworkFixtureServer.Reply(206,Map.of("Content-Type","video/mp4","Content-Range","bytes 2-4/10"),"CDE".getBytes(StandardCharsets.UTF_8)))){
            JSONObject policy=new JSONObject().put("proxy",new JSONArray().put(new JSONObject().put("hosts",new JSONArray().put("fixture.invalid")).put("urls",new JSONArray().put("http://127.0.0.1:"+proxy.port()))));
            String media=prepare("http://fixture.invalid/start",new JSONObject().put("X-Private-Token","fixture").put("Cookie","secret=fixture"),policy);
            try(Response response=local.newCall(new Request.Builder().url(media).header("Range","bytes=2-4").build()).execute()){
                assertEquals(206,response.code());assertEquals("CDE",response.body().string());assertEquals("bytes 2-4/10",response.header("Content-Range"));
            }
            proxy.take();NetworkFixtureServer.Received second=proxy.take();assertEquals("http://cdn.invalid/media",second.path);assertEquals("identity",second.headers.get("accept-encoding"));assertNull(second.headers.get("x-private-token"));assertNull(second.headers.get("cookie"));
        }
    }
    @Test public void mediaPolicyDoesNotChangeAnotherPreparedSession() throws Exception {
        try(NetworkFixtureServer server=new NetworkFixtureServer(r->new NetworkFixtureServer.Reply(200,Map.of("Content-Type","video/mp4"),r.headers.getOrDefault("x-policy","none").getBytes(StandardCharsets.UTF_8)))){
            String url="http://fixture.invalid:"+server.port()+"/file";
            String a=prepare(url,new JSONObject(),policy("first-value"),"fixture.invalid=127.0.0.1"),b=prepare(url,new JSONObject(),policy("second-value"),"fixture.invalid=127.0.0.1");
            for(String media:Arrays.asList(a,b,a))try(Response response=local.newCall(new Request.Builder().url(media).build()).execute()){
                assertEquals(200,response.code());assertEquals(media.equals(a)?"first-value":"second-value",response.body().string());server.take();
            }
        }
    }
    @Test public void systemMediaProxyRemainsFallbackAndMatchedSourceProxyTakesPriority() throws Exception {
        try(NetworkFixtureServer fallback=new NetworkFixtureServer(r->NetworkFixtureServer.Reply.text("fallback"));
            NetworkFixtureServer selected=new NetworkFixtureServer(r->r.path.contains("/start")?NetworkFixtureServer.Reply.redirect(302,"http://cdn.invalid/final"):NetworkFixtureServer.Reply.text("source"))){
            JSONObject settings=new JSONObject().put("version",1).put("enabled",true).put("http",new JSONObject().put("host","127.0.0.1").put("port",fallback.port()));
            for(boolean explicit:Arrays.asList(false,true)){
                JSONObject choice=explicit?new JSONObject().put("proxy",new JSONArray().put(new JSONObject().put("hosts",new JSONArray().put("fixture.invalid")).put("urls",new JSONArray().put("http://127.0.0.1:"+selected.port())))):new JSONObject();
                SourceNetworkContext captured=new SourceNetworkContext(context,new JSONObject().put("configurationID",UUID.randomUUID().toString()).put("networkPolicy",choice));
                OkHttpClient client=MediaRequestNetworkPolicy.decode(SourceNetworkRelay.encode(settings.toString())).withSource(captured).client(local);
                try(Response response=client.newCall(new Request.Builder().url("http://fixture.invalid/start").build()).execute()){
                    assertEquals(200,response.code());assertEquals(explicit?"source":"fallback",response.body().string());
                }
            }
            fallback.take();assertTrue(fallback.requests.isEmpty());selected.take();assertEquals("http://cdn.invalid/final",selected.take().path);
        }
    }
    @Test public void unsupportedSystemProxyIsNotSilentlyBypassed() throws Exception {
        SourceNetworkContext captured=new SourceNetworkContext(context,new JSONObject().put("configurationID",UUID.randomUUID().toString()));
        MediaRequestNetworkPolicy policy=MediaRequestNetworkPolicy.decode(SourceNetworkRelay.encode("{\"version\":1,\"enabled\":true,\"unsupported\":true}")).withSource(captured);
        try(Response ignored=policy.client(local).newCall(new Request.Builder().url("https://fixture.invalid/file").build()).execute()){fail();}
        catch(IllegalArgumentException expected){assertTrue(expected.getMessage().contains("Unsupported media"));}
    }
    @Test public void sourcePolicyFailureNeverRetriesWithoutSelectedDNS() throws Exception {
        JSONObject policy=new JSONObject().put("doh",new JSONObject().put("url","https://127.0.0.1:9/query"));
        String media=prepare("http://fixture.invalid/stream.mp4",new JSONObject(),policy);
        try(Response response=local.newCall(new Request.Builder().url(media).build()).execute()){assertEquals(502,response.code());}
    }

    private JSONObject evidence(String media) throws Exception {
        String id=media.substring(media.indexOf("/proxy/media/")+13).split("/")[0];
        try(Response response=local.newCall(new Request.Builder().url("http://127.0.0.1:9978/v1/media-failure")
            .post(RequestBody.create(new JSONObject().put("sessionID",id).toString(),MediaType.get("application/json"))).build()).execute()){
            assertEquals(200,response.code());return new JSONObject(response.body().string());
        }
    }
    @Test public void typedMediaFailureReportsHTTPStatusAndNextSuccessfulRangeClearsIt() throws Exception {
        java.util.concurrent.atomic.AtomicInteger status=new java.util.concurrent.atomic.AtomicInteger(403);
        try(NetworkFixtureServer server=new NetworkFixtureServer(r->new NetworkFixtureServer.Reply(status.get(),Map.of("Content-Type","video/mp4"),new byte[]{1,2,3}))){
            String media=prepare("http://fixture.invalid:"+server.port()+"/file",new JSONObject().put("Cookie","private=secret"),policy("captured"),"fixture.invalid=127.0.0.1");
            for(int code:new int[]{403,503,206}){
                status.set(code);
                try(Response response=local.newCall(new Request.Builder().url(media).header("Range","bytes=0-2").build()).execute()){assertEquals(code,response.code());response.body().bytes();}
                server.take();JSONObject result=evidence(media);
                if(code<400)assertTrue(result.isNull("failure"));
                else { JSONObject failure=result.getJSONObject("failure");assertEquals("http",failure.getString("kind"));assertEquals(code,failure.getInt("status"));assertTrue(failure.getLong("ageMilliseconds")<10000);assertEquals(4,failure.length()); }
                assertFalse(result.toString().contains("secret"));assertFalse(result.toString().contains("fixture.invalid"));
            }
        }
    }
    @Test public void failedHLSSegmentSurvivesSuccessfulSiblingEvidence() throws Exception {
        try(NetworkFixtureServer server=new NetworkFixtureServer(r->{
            if(r.path.equals("/main"))return NetworkFixtureServer.Reply.text("#EXTM3U\n#EXTINF:2,\nfail.ts\n#EXTINF:2,\ngood.ts\n");
            return new NetworkFixtureServer.Reply(r.path.contains("fail")?403:200,Map.of("Content-Type","video/mp2t"),new byte[]{1});
        })){
            String media=prepare("http://fixture.invalid:"+server.port()+"/main",new JSONObject(),policy("captured"),"fixture.invalid=127.0.0.1");
            List<String> parts;
            try(Response response=local.newCall(new Request.Builder().url(media).build()).execute()){parts=children(response.body().string());}server.take();assertEquals(2,parts.size());
            for(String part:parts){try(Response response=local.newCall(new Request.Builder().url(part).build()).execute()){response.body().bytes();}server.take();}
            JSONObject failure=evidence(media).getJSONObject("failure");assertEquals("http",failure.getString("kind"));assertEquals(403,failure.getInt("status"));
        }
    }
    @Test public void expiredCapabilityIsDistinctFromPluginAndTransportFailure() throws Exception {
        JSONObject failure=evidence("http://127.0.0.1:9978/proxy/media/"+UUID.randomUUID()).getJSONObject("failure");
        assertEquals("session_expired",failure.getString("kind"));assertEquals(410,failure.getInt("status"));
    }

    @Test public void rewrappingPreparedMediaRetainsCapturedSourceRules() throws Exception {
        try(NetworkFixtureServer server=new NetworkFixtureServer(r->NetworkFixtureServer.Reply.text(r.headers.getOrDefault("x-policy","missing")))){
            String media=prepare("http://fixture.invalid:"+server.port()+"/file",new JSONObject(),policy("captured"),"fixture.invalid=127.0.0.1");
            String id=media.substring(media.lastIndexOf('/')+1);
            BridgeMediaSessionRegistry.Session copy=BridgeMediaSessionRegistry.withNetworkPolicy(id,MediaRequestNetworkPolicy.decode(SourceNetworkRelay.encode("{\"version\":1,\"enabled\":false}")));
            try(Response response=local.newCall(new Request.Builder().url("http://127.0.0.1:9978/proxy/media/"+copy.id).build()).execute()){
                assertEquals(200,response.code());assertEquals("captured",response.body().string());
            }
            server.take();
        }
    }

    @Test public void fullAndPartialRangePlaylistsAreRewrittenBeforePlayerReadsChildren() throws Exception {
        byte[] playlist="#EXTM3U\n#EXTINF:2,\nsegment.ts\n".getBytes(StandardCharsets.UTF_8);
        try(NetworkFixtureServer server=new NetworkFixtureServer(r->{
            String range=r.headers.get("range");
            if(range!=null){int end=range.equals("bytes=0-")?playlist.length-1:6;return new NetworkFixtureServer.Reply(206,
                Map.of("Content-Type","application/vnd.apple.mpegurl","Content-Range","bytes 0-"+end+"/"+playlist.length),Arrays.copyOf(playlist,end+1));}
            return new NetworkFixtureServer.Reply(200,Map.of("Content-Type","application/vnd.apple.mpegurl"),playlist);
        })){
            for(String range:Arrays.asList("bytes=0-","bytes=0-6")){
                String media=prepare("http://fixture.invalid:"+server.port()+"/opaque",new JSONObject(),policy("captured"),"fixture.invalid=127.0.0.1");
                try(Response response=local.newCall(new Request.Builder().url(media).header("Range",range).build()).execute()){
                    assertEquals(200,response.code());assertEquals(1,children(response.body().string()).size());assertNull(response.header("Content-Range"));
                }
                assertEquals(range,server.take().headers.get("range"));
                if(range.equals("bytes=0-6"))assertNull(server.take().headers.get("range"));
            }
        }
    }
}
