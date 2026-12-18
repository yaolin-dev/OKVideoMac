package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.io.*;
import java.nio.ByteBuffer;
import java.util.*;

public class PrefixedIsoMediaTest {
    private static byte[] box(String type, byte[] payload) throws Exception {
        ByteArrayOutputStream out=new ByteArrayOutputStream(); DataOutputStream d=new DataOutputStream(out);
        d.writeInt(payload.length+8);d.writeBytes(type);d.write(payload);return out.toByteArray();
    }
    private static byte[] join(byte[]... values) throws Exception { ByteArrayOutputStream b=new ByteArrayOutputStream(); for(byte[] v:values)b.write(v);return b.toByteArray(); }
    private static byte[] file(boolean offsetsIncludePrefix, int trailer) throws Exception {
        byte[] ftyp=box("ftyp",new byte[16]);
        byte[] table=ByteBuffer.allocate(12).putInt(0).putInt(1).putInt(0).array();
        byte[] moov=box("moov",box("trak",box("mdia",box("minf",box("stbl",box("stco",table))))));
        table=ByteBuffer.allocate(12).putInt(0).putInt(1).putInt(ftyp.length+moov.length+8+(offsetsIncludePrefix?8:0)).array();
        moov=box("moov",box("trak",box("mdia",box("minf",box("stbl",box("stco",table))))));
        byte[] data=new byte[20000];for(int i=0;i<data.length;i++)data[i]=(byte)((i*31+i/256)%251);
        return join(new byte[]{(byte)137,80,78,71,13,10,26,10},ftyp,moov,box("mdat",data),new byte[trailer]);
    }
    private static Object[] raw(byte[] bytes) {return new Object[]{206,"application/octet-stream",new ByteArrayInputStream(bytes)};}
    private static PrefixedIsoMedia.Source source(byte[] file,List<String> requests,boolean ignoreRange) {
        return range->{requests.add(range);long[] r=VirtualMediaRange.requestedRange(range);int a=ignoreRange?0:(int)r[0],b=r[1]<0?file.length:Math.min(file.length,(int)r[1]+1);return raw(a>=file.length?new byte[0]:Arrays.copyOfRange(file,a,b));};
    }
    private static byte[] all(Object[] response) throws Exception {try(InputStream in=(InputStream)response[2]){ByteArrayOutputStream b=new ByteArrayOutputStream();byte[] buf=new byte[1024];for(int n;(n=in.read(buf))!=-1;)b.write(buf,0,n);return b.toByteArray();}}
    @Test public void provesContainerCoordinatesRangesAndActualEOF() throws Exception {
        byte[] f=file(false,19);List<String> requests=new ArrayList<>();PrefixedIsoMedia.Source source=source(f,requests,false);Object[] raw=raw(f);
        PrefixedIsoMedia proof=PrefixedIsoMedia.inspect(raw,source);assertNotNull(proof);assertEquals(f.length-8,proof.length);assertArrayEquals(f,all(raw));
        Object[] output=proof.open("bytes=0-",source,false);assertArrayEquals(Arrays.copyOfRange(f,8,f.length),all(output));
        assertEquals("bytes 0-"+(proof.length-1)+"/"+proof.length,((Map<?,?>)output[3]).get("Content-Range"));
        assertArrayEquals(Arrays.copyOfRange(f,4104,8200),all(proof.open("bytes=4096-8191",source,false)));
        assertEquals(Integer.valueOf(416),proof.open("bytes="+proof.length+"-",source,false)[0]);
    }
    @Test public void normalFilesAndRealImagesRemainByteIdenticalWithoutProbes() throws Exception {
        for(byte[] f:new byte[][]{Arrays.copyOfRange(file(false,0),8,20008),new byte[]{(byte)137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82},new byte[]{1,2,3}}){
            Object[] raw=raw(f);assertNull(PrefixedIsoMedia.inspect(raw,r->{throw new AssertionError("unexpected probe");}));assertArrayEquals(f,all(raw));
        }
    }
    @Test public void fake206IgnoringRangeDoesNotAuthorizeRepair() throws Exception {
        byte[] f=file(false,0);Object[] raw=raw(f);assertNull(PrefixedIsoMedia.inspect(raw,source(f,new ArrayList<>(),true)));assertArrayEquals(f,all(raw));
    }
    @Test public void alreadyPhysicalChunkOffsetsAreNotShifted() throws Exception {
        byte[] f=file(true,0);assertNull(PrefixedIsoMedia.inspect(raw(f),source(f,new ArrayList<>(),false)));
    }
    @Test public void atomSizeIsNotEvidenceOfEOF() throws Exception {
        byte[] f=file(false,70000);assertNull(PrefixedIsoMedia.inspect(raw(f),source(f,new ArrayList<>(),false)));
    }
    @Test public void failedProbeDoesNotConsumeOriginalStream() throws Exception {
        byte[] f=file(false,0);Object[] raw=raw(f);assertNull(PrefixedIsoMedia.inspect(raw,r->{throw new IOException("synthetic failure");}));assertArrayEquals(f,all(raw));
    }
    @Test public void malformedChunkTableFailsClosed() throws Exception {
        byte[] f=file(false,0);for(int i=0;i<f.length-4;i++)if(f[i]=='s'&&f[i+1]=='t'&&f[i+2]=='c'&&f[i+3]=='o'){Arrays.fill(f,i+8,i+12,(byte)255);break;}
        assertNull(PrefixedIsoMedia.inspect(raw(f),source(f,new ArrayList<>(),false)));
    }
    @Test public void verifiedReopenPreservesErrorsAndRejectsNonMedia() throws Exception {
        byte[] bytes = file(false, 0);
        PrefixedIsoMedia proof = PrefixedIsoMedia.inspect(raw(bytes), source(bytes, new ArrayList<>(), false));
        for (int status : new int[]{206, 401, 403, 503}) {
            MediaProbeBudget.ResponseFailure rejected = assertThrows(MediaProbeBudget.ResponseFailure.class,
                    () -> proof.open("bytes=100-200", range ->
                            new Object[]{status, "text/html", new ByteArrayInputStream(new byte[101])}, false));
            assertEquals(status, rejected.status);
            assertEquals(status == 503, rejected.retryable);
            assertEquals(status == 206 ? "non_media_response" : null, rejected.terminalReason());
        }
    }
    @Test public void changedStatusOnReopenIsNotAdvertisedAs206() throws Exception {
        byte[] f=file(false,0);PrefixedIsoMedia proof=PrefixedIsoMedia.inspect(raw(f),source(f,new ArrayList<>(),false));assertNotNull(proof);
        try{proof.open("bytes=1-",r->new Object[]{200,"video/mp4",new ByteArrayInputStream(f)},false);fail();}catch(IOException expected){}
    }
    @Test public void headUsesProofWithoutOpeningBody() throws Exception {
        byte[] f=file(false,0);PrefixedIsoMedia proof=PrefixedIsoMedia.inspect(raw(f),source(f,new ArrayList<>(),false));assertNotNull(proof);
        assertEquals(206,proof.open("bytes=0-",r->{throw new AssertionError();},true)[0]);
    }
}
