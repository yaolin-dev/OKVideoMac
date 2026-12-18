package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

public final class HLSManifestTest {
    private String rewrite(String body, Map<String,String> inherited, List<String> urls, List<Map<String,String>> vars) throws Exception {
        return new String(HLSManifest.rewrite(new ByteArrayInputStream(body.getBytes(StandardCharsets.UTF_8)),
            "https://fixture.invalid/final/master.m3u8?name=video", inherited, (url, variables) -> {
                urls.add(url); vars.add(variables); return "/owned/"+urls.size();
            }), StandardCharsets.UTF_8);
    }
    @Test public void sniffingPreservesEveryNonManifestByteAndRecognizesOpaquePlaylists() throws Exception {
        byte[] media = "0123456789binary".getBytes(StandardCharsets.UTF_8);
        HLSManifest.Probe binary = HLSManifest.probe(new ByteArrayInputStream(media), "application/octet-stream", "https://fixture.invalid/proxy");
        assertFalse(binary.hls); assertArrayEquals(media, binary.stream.readAllBytes());
        byte[] manifest = "#EXTM3U\nseg.ts\n".getBytes(StandardCharsets.UTF_8);
        HLSManifest.Probe hls = HLSManifest.probe(new ByteArrayInputStream(manifest), "application/octet-stream", "https://fixture.invalid/proxy");
        assertTrue(hls.hls); assertArrayEquals(manifest, hls.stream.readAllBytes());
    }
    @Test public void masterTracksKeysMapsAndPartsKeepAttributesButBindEveryURL() throws Exception {
        List<String> urls=new ArrayList<>();List<Map<String,String>> vars=new ArrayList<>();
        String input="#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",URI=\"audio.m3u8\"\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI=\"https://cross.invalid/sub.m3u8\"\n#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=200,URI=\"iframe.m3u8\"\n#EXT-X-KEY:METHOD=AES-128,URI=\"key?a=b,c\"\n#EXT-X-MAP:URI=\"init.mp4\",BYTERANGE=\"20@0\"\n#EXT-X-PART:DURATION=0.5,URI=\"part.m4s\"\n#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"next.m4s\"\n#EXT-X-RENDITION-REPORT:URI=\"other.m3u8\",LAST-MSN=2\n#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO=\"a\"\nvideo.m3u8\n";
        String result=rewrite(input,Collections.emptyMap(),urls,vars);
        assertEquals(9,urls.size());assertTrue(urls.contains("https://fixture.invalid/final/key?a=b,c"));
        assertTrue(urls.contains("https://cross.invalid/sub.m3u8"));assertTrue(result.contains("BYTERANGE=\"20@0\""));
        assertTrue(result.contains("LAST-MSN=2"));assertFalse(result.contains(".m3u8"));assertFalse(result.contains("invalid"));
    }
    @Test public void variableDefinitionsImportsAndQueryParametersFollowChildScope() throws Exception {
        List<String> urls=new ArrayList<>();List<Map<String,String>> vars=new ArrayList<>();
        rewrite("#EXTM3U\n#EXT-X-DEFINE:NAME=\"folder\",VALUE=\"media\"\n#EXT-X-DEFINE:QUERYPARAM=\"name\"\n{$folder}/{$name}.m3u8\n",Collections.emptyMap(),urls,vars);
        assertEquals("https://fixture.invalid/final/media/video.m3u8",urls.get(0));
        Map<String,String> inherited=vars.get(0);urls.clear();vars.clear();
        String result=rewrite("#EXTM3U\n#EXT-X-DEFINE:IMPORT=\"folder\"\n#EXTINF:2,\n../{$folder}/seg.ts\n",inherited,urls,vars);
        assertEquals("https://fixture.invalid/media/seg.ts",urls.get(0));assertFalse(result.contains("DEFINE"));assertFalse(result.contains("{$"));
    }
    @Test public void byteRangeAndDiscontinuityRemainUnchanged() throws Exception {
        List<String> urls=new ArrayList<>();
        String result=rewrite("#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:4\n#EXTINF:2,\n#EXT-X-BYTERANGE:100@20\nstream.mp4\n#EXT-X-DISCONTINUITY\n#EXTINF:2,\n#EXT-X-BYTERANGE:100\nstream.mp4\n#EXT-X-ENDLIST\n",Collections.emptyMap(),urls,new ArrayList<>());
        assertEquals(urls.get(0),urls.get(1));assertTrue(result.contains("#EXT-X-BYTERANGE:100@20"));assertTrue(result.contains("#EXT-X-DISCONTINUITY"));assertTrue(result.contains("#EXT-X-ENDLIST"));
    }
    @Test public void inlineKeysStayInlineAndUnsupportedRoutesFailExplicitly() throws Exception {
        List<String> urls=new ArrayList<>();
        assertTrue(rewrite("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"data:application/octet-stream;base64,AAAA\"\n",Collections.emptyMap(),urls,new ArrayList<>()).contains("data:"));assertTrue(urls.isEmpty());
        for(String body:Arrays.asList("file:///private/key", "{$missing}/v.ts", "#EXT-X-CONTENT-STEERING:SERVER-URI=\"steering.json\"", "#EXT-X-KEY:METHOD=AES-128,URI=unquoted")){
            try { rewrite("#EXTM3U\n"+body,Collections.emptyMap(),new ArrayList<>(),new ArrayList<>());fail(); }catch(IOException expected){}
        }
    }
    @Test public void invalidEncodingAndOversizedBodiesCloseTheInput() throws Exception {
        for(byte[] body:Arrays.asList(new byte[]{(byte)0xff},new byte[4*1024*1024+1])){
            boolean[] closed={false};InputStream input=new ByteArrayInputStream(body){@Override public void close(){closed[0]=true;}};
            try { HLSManifest.rewrite(input,"https://fixture.invalid/v.m3u8",Collections.emptyMap(),(u,v)->u);fail(); }catch(IOException expected){}
            assertTrue(closed[0]);
        }
    }
    @Test public void childCannotCrossSessionOrHeaderRevisionAndReloadQueryIsBounded() throws Exception {
        BridgeMediaSessionRegistry.Session a=new BridgeMediaSessionRegistry.Session("A","https://fixture.invalid/main.m3u8",Collections.emptyMap(),null);
        BridgeMediaSessionRegistry.Session b=new BridgeMediaSessionRegistry.Session("B","https://fixture.invalid/main.m3u8",Collections.emptyMap(),null);
        String path=a.registerHLSResource("https://cdn.invalid/video.m3u8?signature=a%2Fb",Collections.singletonMap("name","value"),a.upstreamFingerprint);
        String child=path.substring(path.lastIndexOf('/')+1);
        String resolved=a.resolveHLSResource(child,Collections.singletonMap("_HLS_msn","42"));
        assertTrue(resolved.contains("signature=a%2Fb"));assertTrue(resolved.contains("_HLS_msn=42"));assertEquals("value",a.hlsVariables(child).get("name"));
        try{b.resolveHLSResource(child,Collections.emptyMap());fail();}catch(IOException expected){}
        try{a.resolveHLSResource(child,Collections.singletonMap("_HLS_msn","http://invalid"));fail();}catch(IOException expected){}
        a.mergeHeaders(Collections.singletonMap("Authorization","changed"));
        try{a.resolveHLSResource(child,Collections.emptyMap());fail();}catch(IOException expected){}
    }
}
