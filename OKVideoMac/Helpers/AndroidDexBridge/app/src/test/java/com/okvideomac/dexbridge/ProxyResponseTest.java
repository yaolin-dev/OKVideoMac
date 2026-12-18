package com.okvideomac.dexbridge;

import fi.iki.elonen.NanoHTTPD;
import fi.iki.elonen.NanoHTTPD.Response;
import org.junit.Test;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import static org.junit.Assert.*;

public class ProxyResponseTest {
    static class Body extends ByteArrayInputStream {
        int closes, reads;
        Body(String text) { super(text.getBytes(StandardCharsets.UTF_8)); }
        @Override public synchronized int read(byte[] b, int off, int len) { reads++; return super.read(b,off,len); }
        @Override public void close() { closes++; }
    }
    static class Owned extends Response {
        int closes;
        Owned(IStatus status, InputStream body, long length) { super(status,"video/mp4",body,length); }
        @Override public void close() throws IOException { closes++; super.close(); }
    }
    static String wire(Object[] response, boolean head) throws IOException {
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        ProxyResponse.relay(new BufferedOutputStream(out),response,head,MediaRelay.QUIET);
        return out.toString("ISO-8859-1");
    }
    @Test public void providerHeadersCannotSetHostFailureClassification() throws Exception {
        String header = "x-OkVideoMac-MEDIA-Failure";
        Response nativeResponse = NanoHTTPD.newFixedLengthResponse(Response.Status.SERVICE_UNAVAILABLE, "text/plain", "busy");
        nativeResponse.addHeader(header, "non_media_response");
        nativeResponse.addHeader("X-Fixture", "kept");
        for (Object[] response : new Object[][]{
                {503, "text/plain", new Body("busy"), Map.of(header, "non_media_response", "X-Fixture", "kept")},
                {nativeResponse}}) {
            String text = wire(response, false).toLowerCase(Locale.ROOT);
            assertTrue(text.startsWith("http/1.1 503"));
            assertTrue(text.contains("x-fixture: kept"));
            assertFalse(text.contains("x-okvideomac-media-failure:"));
        }
    }
    @Test public void legacyArrayIgnoresLengthAndKeepsChunking() throws Exception {
        Body body=new Body("ABC");
        String text=wire(new Object[]{200,"video/mp4",body,Map.of("Content-Length","99")},false);
        assertTrue(text.contains("Transfer-Encoding: chunked")); assertFalse(text.contains("Content-Length"));
        assertTrue(text.endsWith("3\r\nABC\r\n0\r\n\r\n")); assertEquals(1,body.closes);
    }
    @Test public void fixedResponseRetainsBytesAndClosesOwnerExactlyOnce() throws Exception {
        Body body=new Body("ABCignored"); Owned response=new Owned(Response.Status.OK,body,3);
        Object[] normalized=ProxyResponse.normalize(new Object[]{response});
        assertSame(normalized,ProxyResponse.normalize(normalized));
        String text=wire(normalized,false);
        assertTrue(text.contains("Content-Length: 3")); assertFalse(text.contains("Transfer-Encoding"));
        assertTrue(text.endsWith("\r\n\r\nABC")); assertEquals(1,body.reads); assertEquals(1,body.closes); assertEquals(1,response.closes);
        ((InputStream)normalized[2]).close(); assertEquals(1,response.closes); assertEquals(1,body.closes);
    }
    @Test public void chunkedResponseIgnoresExplicitLengthLikeUpstream() throws Exception {
        Response response=NanoHTTPD.newChunkedResponse(Response.Status.OK,"video/mp4",new Body("ABC"));
        response.addHeader("Content-Length","999");
        String text=wire(new Object[]{response},false);
        assertTrue(text.contains("Transfer-Encoding: chunked")); assertFalse(text.contains("Content-Length"));
        assertTrue(text.endsWith("3\r\nABC\r\n0\r\n\r\n"));
    }
    @Test public void rangeIsBoundedForBothResponseForms() throws Exception {
        for(boolean full:new boolean[]{false,true}) {
            Body body=new Body("ABCDEFG");
            Response response=new Owned(Response.Status.PARTIAL_CONTENT,body,3);
            response.addHeader("Content-Range","bytes 10-12/20"); response.addHeader("Accept-Ranges","bytes");
            String text=wire(full?new Object[]{response}:new Object[]{206,"video/mp4",body,Map.of("Content-Range","bytes 10-12/20")},false);
            assertTrue(text.startsWith("HTTP/1.1 206")); assertTrue(text.contains("bytes 10-12/20"));
            assertTrue(text.contains("Content-Length: 3\r\n")); assertFalse(text.contains("Transfer-Encoding"));
            assertFalse(text.contains("DEFG")); assertEquals(1,body.closes); assertEquals(1,body.reads);
        }
    }
    @Test public void rangeFramingUsesVerifiedCoordinatesRatherThanUntrustedLength() throws Exception {
        for (boolean head : new boolean[]{false, true}) {
            Body body = new Body("ABCignored");
            String text = wire(new Object[]{206, "video/mp4", body,
                    Map.of("Content-Range", "bytes 10-12/20", "Content-Length", "999999")}, head);
            assertTrue(text.contains("Content-Length: 3\r\n"));
            assertFalse(text.contains("Transfer-Encoding"));
            assertTrue(text.endsWith(head ? "\r\n\r\n" : "\r\n\r\nABC"));
            assertEquals(head ? 0 : 1, body.reads); assertEquals(1, body.closes);
        }
    }
    @Test public void truncatedResponsesFailWithoutSuccessTerminator() throws Exception {
        for(boolean chunked:new boolean[]{false,true}) {
            Body body=new Body("AB"); Response response=new Owned(Response.Status.PARTIAL_CONTENT,body,chunked?-1:3);
            response.addHeader("Content-Range","bytes 0-2/10"); ByteArrayOutputStream out=new ByteArrayOutputStream();
            try {ProxyResponse.relay(new BufferedOutputStream(out),new Object[]{response},false,MediaRelay.QUIET);fail();}
            catch(MediaRelay.Failure expected) {assertEquals("truncated_upstream",expected.category);assertEquals(2,expected.bytesWritten);}
            assertFalse(out.toString().endsWith("0\r\n\r\n")); assertEquals(1,body.closes);
        }
    }
    @Test public void headAndNoContentNeverReadBody() throws Exception {
        for(int code:new int[]{200,204,304}) {
            Body body=new Body("ABC"); Response response=new Owned(Response.Status.lookup(code),body,3);
            String text=wire(new Object[]{response},code==200);
            assertEquals(text.indexOf("\r\n\r\n")+4,text.length()); assertEquals(0,body.reads); assertEquals(1,body.closes);
            if(code==200) assertTrue(text.contains("Content-Length: 3")); else assertFalse(text.contains("Transfer-Encoding"));
        }
    }
    @Test public void redirectAndErrorMetadataSurvive() throws Exception {
        for(int code:new int[]{302,401,403,416,500}) {
            Response response=NanoHTTPD.newFixedLengthResponse(Response.Status.lookup(code),"text/plain","failure");
            response.addHeader("Location","https://example.invalid/next"); response.addHeader("X-Fixture","value");
            String text=wire(new Object[]{response},false);
            assertTrue(text.startsWith("HTTP/1.1 "+code)); assertTrue(text.contains("https://example.invalid/next"));
            assertTrue(text.contains("X-Fixture: value")); assertTrue(text.endsWith("failure"));
            assertEquals(code>=400,text.contains("X-TV-Proxy-Error: 1"));
        }
    }
    @Test public void customStatusAndExplicitLengthArePreserved() throws Exception {
        Response response=new Owned(new Response.IStatus(){public int getRequestStatus(){return 299;}public String getDescription(){return "299 Fixture";}},new Body("ABC"),99);
        response.addHeader("Content-Length","2"); String text=wire(new Object[]{response},false);
        assertTrue(text.startsWith("HTTP/1.1 299")); assertTrue(text.contains("Content-Length: 2")); assertTrue(text.endsWith("\r\n\r\nAB"));
    }
    @Test public void headerFailureClosesResponseWithoutReading() throws Exception {
        Body body=new Body("ABC"); Owned response=new Owned(Response.Status.OK,body,3);
        OutputStream closed=new OutputStream(){public void write(int b)throws IOException{throw new IOException("closed");}};
        try {ProxyResponse.relay(new BufferedOutputStream(closed),new Object[]{response},false,MediaRelay.QUIET);fail();}
        catch(MediaRelay.Failure expected){assertEquals("client_transport_interrupted",expected.category);}
        assertEquals(0,body.reads);assertEquals(1,body.closes);assertEquals(1,response.closes);
    }
    @Test public void ownerEpochCancellationClosesFullResponse() throws Exception {
        Body body=new Body("ABC");Owned response=new Owned(Response.Status.OK,body,3);
        Object[] normalized=ProxyResponse.normalize(new Object[]{response});String scope=UUID.randomUUID().toString();
        normalized[2]=ProviderMediaEpoch.guard((InputStream)normalized[2],scope,ProviderMediaEpoch.current(scope));
        ProviderMediaEpoch.advance(scope);
        try {wire(normalized,false);fail();}catch(MediaRelay.Failure expected){assertEquals("session_changed",expected.category);}
        assertEquals(0,body.reads);assertEquals(1,body.closes);assertEquals(1,response.closes);
    }
    @Test public void invalidHeadersAndConflictingLengthsFailBeforeCommit() throws Exception {
        for(String kind:new String[]{"injection","negative","overflow","range"}) {
            Body body=new Body("ABC");Owned response=new Owned(Response.Status.PARTIAL_CONTENT,body,3);
            if(kind.equals("injection")) response.addHeader("X-Fixture","a\r\nInjected: true");
            if(kind.equals("negative")) response.addHeader("Content-Length","-2");
            if(kind.equals("overflow")) response.addHeader("Content-Length","99999999999999999999999999");
            if(kind.equals("range")) response.addHeader("Content-Range","bytes 0-1/10");
            ByteArrayOutputStream out=new ByteArrayOutputStream();
            try {ProxyResponse.relay(new BufferedOutputStream(out),new Object[]{response},false,MediaRelay.QUIET);fail(kind);}
            catch(IOException expected) {assertEquals(0,out.size());}
            assertEquals(0,body.reads);assertEquals(1,body.closes);assertEquals(1,response.closes);
        }
    }
    @Test public void invalidArrayStillClosesItsBody() throws Exception {
        Body body=new Body("ABC");try{wire(new Object[]{"200","video/mp4",body},false);fail();}catch(IOException expected){}
        assertEquals(1,body.closes);
    }
    @Test public void transportHeadersCannotOverrideBridgeFraming() throws Exception {
        Response response=NanoHTTPD.newFixedLengthResponse("ABC");response.addHeader("Connection","X-Private-Hop");
        response.addHeader("X-Private-Hop","secret");response.addHeader("Transfer-Encoding","gzip");
        response.addHeader("Content-Type","video/mp4");String text=wire(new Object[]{response},false);
        assertFalse(text.contains("secret"));assertFalse(text.contains("Transfer-Encoding"));
        assertEquals(text.indexOf("Content-Type:"),text.lastIndexOf("Content-Type:"));assertTrue(text.contains("Content-Type: video/mp4"));
    }
    @Test public void gzipPreferenceDoesNotMislabelOriginalBytes() throws Exception {
        Response response=NanoHTTPD.newFixedLengthResponse("ABC");response.setGzipEncoding(true);
        String text=wire(new Object[]{response},false);assertFalse(text.contains("Content-Encoding"));assertTrue(text.endsWith("ABC"));
        response=NanoHTTPD.newFixedLengthResponse("encoded-by-provider");response.addHeader("Content-Encoding","gzip");
        text=wire(new Object[]{response},false);assertTrue(text.contains("Content-Encoding: gzip"));assertTrue(text.endsWith("encoded-by-provider"));
    }
    @Test public void unknownLengthClosesAtEofAndNextRequestIsIndependent() throws Exception {
        try {wire(new Object[]{new Owned(Response.Status.OK,new Body("A"),5)},false);fail();}catch(MediaRelay.Failure expected){}
        Body body=new Body("ABC");String text=wire(new Object[]{new Owned(Response.Status.OK,body,-1)},false);
        assertTrue(text.endsWith("0\r\n\r\n"));assertEquals(1,body.closes);
    }
}
