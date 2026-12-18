package com.okvideomac.dexbridge;

import android.content.Context;
import android.os.Bundle;
import androidx.test.platform.app.InstrumentationRegistry;
import fi.iki.elonen.NanoHTTPD;
import junit.framework.TestCase;
import org.json.JSONObject;
import java.io.*;
import java.lang.reflect.*;
import java.util.*;
import java.util.concurrent.*;

/** Explicit external-player fixture; never included in the production APK. */
public final class NativeProxyPlaybackFixture extends TestCase {
    static final CountDownLatch done = new CountDownLatch(1);
    static final List<String> ranges = new CopyOnWriteArrayList<>();
    static final java.util.concurrent.atomic.AtomicInteger separatedOpens = new java.util.concurrent.atomic.AtomicInteger();
    public void testServeOriginalPlayer() throws Exception {
        assertEquals("true", InstrumentationRegistry.getArguments().getString("externalPlayer"));
        Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();
        BridgeServer.start(context);
        int port=FongMiCompatProxyServer.ensureStarted(context);
        String jar="https://unit.invalid/native-response.jar",suffix=UUID.randomUUID().toString();
        JSONObject payload=new JSONObject().put("providerOwnerID","native-"+suffix).put("configurationID","native-"+suffix)
                .put("siteKey","native-"+suffix).put("jarURL",jar).put("jarMD5","");
        BridgeProviderOwnerRegistry.Binding owner=BridgeProviderOwnerRegistry.bind(payload,jar);
        Field field=DexSpiderRegistry.class.getDeclaredField("proxyMethods");field.setAccessible(true);
        ((Map<String,Method>)field.get(DexSpiderRegistry.get(context))).put(jar,NativeProxyPlaybackFixture.class.getMethod("proxy",Map.class));
        try(FongMiCompatProxyServer.Lease ignored=FongMiCompatProxyServer.acquire(context,owner)) {
            JSONObject urls=new JSONObject();
            for(String form:new String[]{"fixed","chunked","array","missing-fixed","missing-chunked","missing-array"}) for(String file:new String[]{"legacy.mp4","legacy.mkv"}) {
                JSONObject value=(JSONObject)BridgeMediaSessionRegistry.securePlaybackResult(new JSONObject().put("parse",0)
                        .put("url","http://127.0.0.1:"+port+"/proxy?do=fixture&form="+form+"&file="+file),false,null,owner);
                urls.put(form+"-"+file,value.getString("url"));
            }
            JSONObject separated=(JSONObject)BridgeMediaSessionRegistry.securePlaybackResult(new JSONObject().put("parse",0)
                    .put("url","http://127.0.0.1:"+port+"/proxy?do=fixture&form=missing-array&file=separated.mp4"),false,null,owner);
            urls.put("missing-array-separated.mp4",separated.getString("url"));
            JSONObject stop=(JSONObject)BridgeMediaSessionRegistry.securePlaybackResult(new JSONObject().put("parse",0)
                    .put("url","http://127.0.0.1:"+port+"/proxy?do=fixture&finish=1"),false,null,owner);
            urls.put("finish",stop.getString("url"));Bundle bundle=new Bundle();bundle.putString("nativeFixture",urls.toString());
            InstrumentationRegistry.getInstrumentation().sendStatus(2,bundle);
            assertTrue("External player did not complete",done.await(180,TimeUnit.SECONDS));
            assertTrue("Player never requested ranges",ranges.size()>6);
            assertTrue("Separated tracks must exercise the range path",separatedOpens.get()>=3);
            assertTrue("Track alternation must reuse verified bytes",separatedOpens.get()<=12);
        }
    }
    public static Object[] proxy(Map<String,String> params) throws Exception {
        if(params.containsKey("finish")) {done.countDown();return new Object[]{NanoHTTPD.newFixedLengthResponse("done")};}
        String file=params.get("file");if(!Arrays.asList("legacy.mp4","legacy.mkv","separated.mp4").contains(file)) throw new IOException("Invalid fixture");
        boolean separated="separated.mp4".equals(file);
        byte[] data;try(InputStream input=InstrumentationRegistry.getInstrumentation().getContext().getAssets().open(separated?"legacy.mp4":file);
                       ByteArrayOutputStream output=new ByteArrayOutputStream()) {
            byte[] buffer=new byte[8192];int count;while((count=input.read(buffer))!=-1)output.write(buffer,0,count);data=output.toByteArray();
        }
        if(separated){data=separateTracks(data);separatedOpens.incrementAndGet();Thread.sleep(150);}
        long[] request=VirtualMediaRange.requestedRange(params.get("range"));int start=request==null?0:(int)request[0];
        int end=request==null||request[1]<0?data.length-1:(int)Math.min(data.length-1,request[1]);
        if(start>end||start<0)return new Object[]{NanoHTTPD.newFixedLengthResponse(NanoHTTPD.Response.Status.RANGE_NOT_SATISFIABLE,"text/plain","range")};
        boolean missing=params.get("form").startsWith("missing-");
        String form=params.get("form").replace("missing-", "");
        Map<String,String> headers=new LinkedHashMap<>();if(!missing)headers.put("Accept-Ranges","bytes");
        if(request!=null) {if(!missing)headers.put("Content-Range","bytes "+start+"-"+end+"/"+data.length);ranges.add(params.get("range"));}
        InputStream stream=separated?new ByteArrayInputStream(data,start,end-start+1){
            @Override public synchronized int read(byte[] bytes,int offset,int length){return super.read(bytes,offset,Math.min(length,2048));}
        }:new ByteArrayInputStream(data,start,end-start+1);String mime=file.endsWith("mp4")?"video/mp4":"video/x-matroska";
        if(missing)mime="application/octet-stream";
        if("array".equals(form))return new Object[]{missing||request!=null?206:200,mime,stream,headers};
        NanoHTTPD.Response response="fixed".equals(form)
                ?NanoHTTPD.newFixedLengthResponse(missing||request!=null?NanoHTTPD.Response.Status.PARTIAL_CONTENT:NanoHTTPD.Response.Status.OK,mime,stream,end-start+1)
                :NanoHTTPD.newChunkedResponse(missing||request!=null?NanoHTTPD.Response.Status.PARTIAL_CONTENT:NanoHTTPD.Response.Status.OK,mime,stream);
        for(Map.Entry<String,String> entry:headers.entrySet())response.addHeader(entry.getKey(),entry.getValue());
        return new Object[]{response};
    }

    // Repack only the bundled synthetic MP4. Keep sample tables and bytes,
    // place each track's chunks together, and leave an unreferenced 6 MiB gap
    // inside mdat. This exercises distant reads without private media assets.
    private static byte[] separateTracks(byte[] original)throws IOException{
        int mdat=-1,moov=-1;
        for(int at=0;at+8<=original.length;at+=read32(original,at)){
            int size=read32(original,at);if(size<8||size>original.length-at)throw new IOException("Invalid synthetic box");
            String type=type(original,at);if(type.equals("mdat"))mdat=at;if(type.equals("moov"))moov=at;
        }
        if(mdat<0||moov<mdat)throw new IOException("Synthetic tail index required");
        byte[] index=Arrays.copyOfRange(original,moov,moov+read32(original,moov));
        List<Integer> tables=new ArrayList<>();offsetTables(index,0,index.length,tables);
        if(tables.size()!=2)throw new IOException("Two synthetic tracks required");
        SortedSet<Integer> offsets=new TreeSet<>();
        for(int table:tables)for(int i=0;i<read32(index,table+12);i++)offsets.add(read32(index,table+16+4*i));
        List<Integer> sorted=new ArrayList<>(offsets);Map<Integer,Integer> sizes=new HashMap<>();
        for(int i=0;i<sorted.size();i++)sizes.put(sorted.get(i),(i+1<sorted.size()?sorted.get(i+1):mdat+read32(original,mdat))-sorted.get(i));
        ByteArrayOutputStream payload=new ByteArrayOutputStream();
        for(int track=0;track<tables.size();track++){
            if(track>0)payload.write(new byte[6*1024*1024]);
            int table=tables.get(track);
            for(int i=0;i<read32(index,table+12);i++){
                int field=table+16+4*i,old=read32(index,field);
                write32(index,field,mdat+8+payload.size());payload.write(original,old,sizes.get(old));
            }
        }
        ByteArrayOutputStream result=new ByteArrayOutputStream();result.write(original,0,mdat);
        byte[] header=new byte[]{0,0,0,0,'m','d','a','t'};write32(header,0,payload.size()+8);
        result.write(header);payload.writeTo(result);result.write(index);return result.toByteArray();
    }
    private static void offsetTables(byte[] data,int start,int end,List<Integer> output)throws IOException{
        for(int at=start;at+8<=end;){
            int n=read32(data,at);if(n<8||n>end-at)throw new IOException("Invalid synthetic index");
            String t=type(data,at);
            if(t.equals("stco"))output.add(at);
            else if(Arrays.asList("moov","trak","mdia","minf","stbl").contains(t))offsetTables(data,at+8,at+n,output);
            at+=n;
        }
    }
    private static String type(byte[] b,int at){return new String(b,at+4,4,java.nio.charset.StandardCharsets.US_ASCII);}
    private static int read32(byte[] b,int at){return java.nio.ByteBuffer.wrap(b,at,4).getInt();}
    private static void write32(byte[] b,int at,int value){java.nio.ByteBuffer.wrap(b,at,4).putInt(value);}
}
