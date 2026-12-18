package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.io.*;
import java.util.*;

public class SizedMatroskaMediaTest {
    private static byte[] file() throws Exception {
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        out.write(new byte[]{0x1a,0x45,(byte)0xdf,(byte)0xa3,(byte)0x8b,0x42,(byte)0x82,(byte)0x88});
        out.write("matroska".getBytes("US-ASCII"));
        out.write(new byte[]{0x18,0x53,(byte)0x80,0x67,0x20,0x75,0x30}); // finite 30000-byte segment
        byte[] content=new byte[30000];new Random(731).nextBytes(content);out.write(content);
        return out.toByteArray();
    }
    private static Object[] raw(byte[] b) {return new Object[]{206,"application/octet-stream",new ByteArrayInputStream(b)};}
    private static PrefixedIsoMedia.Source source(byte[] b,boolean ignore) {
        return request->{long[] r=VirtualMediaRange.requestedRange(request);int start=ignore?0:(int)r[0];int end=r[1]<0?b.length:Math.min(b.length,(int)r[1]+1);return raw(Arrays.copyOfRange(b,Math.min(start,b.length),end));};
    }
    private static byte[] all(Object[] r) throws Exception {try(InputStream in=(InputStream)r[2]) {ByteArrayOutputStream out=new ByteArrayOutputStream();byte[] b=new byte[4096];for(int n;(n=in.read(b))>=0;)out.write(b,0,n);return out.toByteArray();}}
    @Test public void provesFiniteLengthNonzeroRangesAndEOFWithoutChangingPayload() throws Exception {
        byte[] b=file();Object[] raw=raw(b);SizedMatroskaMedia proof=SizedMatroskaMedia.inspect(raw,source(b,false));
        assertNotNull(proof);assertEquals(b.length,proof.length);assertArrayEquals(b,all(proof.decorate(raw,"bytes=0-")));
        Object[] range=proof.open("bytes=4096-8191",source(b,false),false);
        assertArrayEquals(Arrays.copyOfRange(b,4096,8192),all(range));
        assertEquals("bytes 4096-8191/"+b.length,((Map<?,?>)range[3]).get("Content-Range"));
        assertEquals(416,proof.open("bytes="+b.length+"-",source(b,false),false)[0]);
        assertEquals(206,proof.open("bytes=0-",r->{throw new AssertionError();},true)[0]);
    }
    @Test public void fake206IgnoringRangeCannotAuthorizeRepair() throws Exception {byte[] b=file();Object[] raw=raw(b);assertNull(SizedMatroskaMedia.inspect(raw,source(b,true)));assertArrayEquals(b,all(raw));}
    @Test public void declaredSizeWithoutExactEOFCannotAuthorizeRepair() throws Exception {byte[] b=file();assertNull(SizedMatroskaMedia.inspect(raw(b),source(Arrays.copyOf(b,b.length+1),false)));assertNull(SizedMatroskaMedia.inspect(raw(b),source(Arrays.copyOf(b,b.length-1),false)));}
    @Test public void normalResponseAndOtherFormatsHaveNoProbeRequests() throws Exception {
        byte[] b=file();Object[] normal={206,"video/x-matroska",new ByteArrayInputStream(b),Collections.singletonMap("Content-Range","bytes 0-"+(b.length-1)+"/"+b.length)};
        assertNull(SizedMatroskaMedia.inspect(normal,r->{throw new AssertionError();}));assertArrayEquals(b,all(normal));
        byte[] other=new byte[9000];Object[] raw=raw(other);assertNull(SizedMatroskaMedia.inspect(raw,r->{throw new AssertionError();}));assertArrayEquals(other,all(raw));
    }
    @Test public void unknownSegmentsWrongDocumentTypeAndTruncationAreRejected() throws Exception {
        byte[] b=file();assertEquals(b.length,SizedMatroskaMedia.declaredLength(b));
        byte[] unknown=b.clone();unknown[20]=0x3f;unknown[21]=(byte)0xff;unknown[22]=(byte)0xff;assertEquals(-1,SizedMatroskaMedia.declaredLength(unknown));
        byte[] wrong=b.clone();wrong[8]='X';assertEquals(-1,SizedMatroskaMedia.declaredLength(wrong));
        for(int i=0;i<23;i++)assertEquals(-1,SizedMatroskaMedia.declaredLength(Arrays.copyOf(b,i)));
    }
    @Test public void failedProofRestoresOriginalStream() throws Exception {byte[] b=file();Object[] raw=raw(b);assertNull(SizedMatroskaMedia.inspect(raw,r->{throw new IOException("synthetic failure");}));assertArrayEquals(b,all(raw));}
    @Test public void verifiedReopenPreservesErrorsAndRejectsNonMedia() throws Exception {
        byte[] bytes = file();
        SizedMatroskaMedia proof = SizedMatroskaMedia.inspect(raw(bytes), source(bytes, false));
        for (int status : new int[]{206, 401, 403, 503}) {
            MediaProbeBudget.ResponseFailure rejected = assertThrows(MediaProbeBudget.ResponseFailure.class,
                    () -> proof.open("bytes=100-200", range ->
                            new Object[]{status, "text/html", new ByteArrayInputStream(new byte[101])}, false));
            assertEquals(status, rejected.status);
            assertEquals(status == 503, rejected.retryable);
            assertEquals(status == 206 ? "non_media_response" : null, rejected.terminalReason());
        }
    }
    @Test public void inconsistentReopenCannotBeAdvertisedAsValidMedia() throws Exception {
        byte[] b=file();SizedMatroskaMedia p=SizedMatroskaMedia.inspect(raw(b),source(b,false));assertNotNull(p);
        for(Object[] response:new Object[][]{
            {200,"text/plain",new ByteArrayInputStream(new byte[0])},
            {206,"video/x-matroska",new ByteArrayInputStream(b),Collections.singletonMap("Content-Encoding","gzip")},
            {206,"video/x-matroska",new ByteArrayInputStream(b),Collections.singletonMap("Content-Range","bytes 0-10/999")}
        }) {try{p.open("bytes=100-200",r->response,false);fail();}catch(IOException expected){}}
    }
    @Test public void transientReadGetsOneBoundedRetryAndPermanentFailureKeepsBytes() throws Exception {
        byte[] b=file();java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();PrefixedIsoMedia.Source valid=source(b,false);
        SizedMatroskaMedia proof=SizedMatroskaMedia.inspect(raw(b),r->{if(calls.getAndIncrement()==0)return new Object[]{503,"text/plain",new ByteArrayInputStream(new byte[0])};return valid.open(r);});
        assertNotNull(proof);assertEquals(3,calls.get());
        calls.set(0);Object[] raw=raw(b);
        assertNull(SizedMatroskaMedia.inspect(raw,r->{calls.incrementAndGet();throw new IOException("synthetic failure");}));
        assertTrue(calls.get()>=2 && calls.get()<=4);assertArrayEquals(b,all(raw));
    }

    @Test public void independentProofReadsOverlapWithinOneBudget() throws Exception {
        byte[] b=file(); PrefixedIsoMedia.Source valid=source(b,false);
        java.util.concurrent.CountDownLatch both=new java.util.concurrent.CountDownLatch(2);
        SizedMatroskaMedia proof=SizedMatroskaMedia.inspect(raw(b),r->{
            both.countDown();
            if(!both.await(2,java.util.concurrent.TimeUnit.SECONDS)) throw new IOException("proofs serialized");
            return valid.open(r);
        });
        assertNotNull(proof);
    }
    @Test public void expiredOptionalProofStillPreservesTheSequentialStream() throws Exception {
        byte[] bytes = file();
        Object[] response = {206, "application/octet-stream", new ByteArrayInputStream(bytes)};
        assertNull(SizedMatroskaMedia.inspect(response, range -> { throw new AssertionError("expired proof"); },
                System.nanoTime() - java.util.concurrent.TimeUnit.SECONDS.toNanos(13), ignored -> {}));
        assertArrayEquals(bytes, PrefixedIsoMedia.take((InputStream) response[2], bytes.length));
    }
    @Test public void spentInitialResponseBudgetDoesNotOpenMoreReads() throws Exception {
        byte[] b=file(); java.util.concurrent.atomic.AtomicBoolean closed=new java.util.concurrent.atomic.AtomicBoolean();
        Object[] response={206,"application/octet-stream",new ByteArrayInputStream(b){public void close(){closed.set(true);}}};
        try { SizedMatroskaMedia.inspect(response,r->{throw new AssertionError("expired budget");},
                System.nanoTime()-java.util.concurrent.TimeUnit.SECONDS.toNanos(25),s->{}); fail(); }
        catch(IOException expected){ assertTrue(closed.get()); }
    }

}
