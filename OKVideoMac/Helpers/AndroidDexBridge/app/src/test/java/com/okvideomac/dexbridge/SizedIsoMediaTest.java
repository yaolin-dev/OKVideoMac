package com.okvideomac.dexbridge;

import org.junit.Test;
import static org.junit.Assert.*;
import java.io.*;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

public class SizedIsoMediaTest {
    @Test public void explicitEmptyAddressTextIsRecognizedWithoutConsumingOtherPlainText() throws Exception {
        for (String text : Arrays.asList("播放链接为空", "Login required", "#EXTM3U\n#EXTINF:5", "00:01 --> 00:03")) {
            byte[] bytes = text.getBytes(java.nio.charset.StandardCharsets.UTF_8);
            Object[] response = {200, "text/plain", new ByteArrayInputStream(bytes)};
            assertEquals(text.equals("播放链接为空"), MediaProbeBudget.reportsEmptyPlaybackAddress(response));
            assertArrayEquals(bytes, all(response));
        }
    }

    @Test public void sequentialStartUsesExistingFrontIndexAndDefersAllOtherRequestsUntilSeek() throws Exception {
        byte[] file = file(false);
        Object[] first = raw(file);
        List<String> calls = new ArrayList<>();
        PrefixedIsoMedia.Source upstream = source(file, calls);
        SizedIsoMedia.PendingProof[] pending = new SizedIsoMedia.PendingProof[1];
        assertNull(SizedIsoMedia.inspect(first, upstream, System.nanoTime(), ignored -> {},
                value -> pending[0] = value, true));
        assertTrue(calls.isEmpty());
        assertNotNull(pending[0]);
        assertTrue(pending[0].hasSequentialStart);
        assertArrayEquals(file, all(first));
        SizedIsoMedia verified = pending[0].verify(upstream, ignored -> {});
        assertNotNull(verified);
        assertEquals(file.length, verified.length);
        assertFalse(calls.contains("bytes=0-"));
        verified.releaseCache();
    }

    @Test public void indexAfterMediaStillGetsItsVerifiedOffsetsBeforePlayback() throws Exception {
        byte[] file = file(true);
        List<String> calls = new ArrayList<>();
        SizedIsoMedia verified = SizedIsoMedia.inspect(raw(file), source(file, calls), System.nanoTime(),
                ignored -> {}, ignored -> fail("a tail index requires indexed access"), true);
        assertNotNull(verified);
        assertFalse(calls.isEmpty());
        assertEquals(file.length, verified.length);
        verified.releaseCache();
    }

    @Test public void slowConnectionLeavesTheInitialMediaStreamIntactAcrossContainerDetection() throws Exception {
        byte[] bytes = file(false);
        Object[] initial = raw(bytes);
        PrefixedIsoMedia.Source source = source(bytes, new ArrayList<>());
        long started = System.nanoTime() - TimeUnit.SECONDS.toNanos(13);
        assertNull(PrefixedIsoMedia.inspect(initial, source, started));
        assertNull(SizedMatroskaMedia.inspect(initial, source, started, ignored -> {}));
        assertNotNull(SizedIsoMedia.inspect(initial, source, started, ignored -> {}));
        assertArrayEquals(bytes, all(initial));
        assertTrue(MediaProbeBudget.headerDeadline(started) <= started + TimeUnit.SECONDS.toNanos(24));
    }

    private static byte[] box(String type, byte[] data) throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream(); DataOutputStream out = new DataOutputStream(bytes);
        out.writeInt(data.length + 8); out.writeBytes(type); out.write(data); return bytes.toByteArray();
    }
    private static byte[] join(byte[]... parts) throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream(); for (byte[] b : parts) bytes.write(b); return bytes.toByteArray();
    }
    private static byte[] file(boolean tailIndex) throws Exception {
        byte[] data = new byte[24000]; for (int i = 0; i < data.length; i++) data[i] = (byte) ((i * 31 + i / 256) % 251);
        byte[] ftyp = box("ftyp", new byte[16]), moov = box("moov", box("free", Arrays.copyOf(data, 12000))), mdat = box("mdat", data);
        return tailIndex ? join(ftyp, mdat, moov) : join(ftyp, moov, mdat);
    }
    private static Object[] raw(byte[] bytes) { return new Object[]{206, "application/octet-stream", new ByteArrayInputStream(bytes)}; }
    private static PrefixedIsoMedia.Source source(byte[] file, List<String> calls) {
        return range -> {
            synchronized(calls) { calls.add(range); } long[] r = VirtualMediaRange.requestedRange(range);
            int start = (int) r[0], end = r[1] < 0 ? file.length : Math.min(file.length, (int) r[1] + 1);
            return raw(start >= file.length ? new byte[0] : Arrays.copyOfRange(file, start, end));
        };
    }
    private static byte[] all(Object[] raw) throws Exception { try (InputStream in = (InputStream) raw[2]) { return in.readAllBytes(); } }

    @Test public void headAndTailIndexBothPreserveMediaAndProveEOF() throws Exception {
        for (boolean atTail : new boolean[]{false, true}) {
            byte[] f = file(atTail); List<String> calls = new ArrayList<>(); Object[] initial = raw(f);
            SizedIsoMedia proof = SizedIsoMedia.inspect(initial, source(f, calls)); assertNotNull(proof);
            assertEquals(f.length, proof.length); assertArrayEquals(f, all(initial));
            assertArrayEquals(f, all(proof.open("bytes=0-", source(f, calls), false)));
            assertEquals("bytes 0-" + (f.length - 1) + "/" + f.length,
                    ((Map<?, ?>) proof.open("bytes=0-", source(f, calls), true)[3]).get("Content-Range"));
        }
    }
    @Test public void tailIndexIsReadOnlyOnceAndServedFromSessionCache() throws Exception {
        byte[] f = file(true); List<String> calls = new ArrayList<>(); PrefixedIsoMedia.Source source = source(f, calls);
        SizedIsoMedia p = SizedIsoMedia.inspect(raw(f), source); assertNotNull(p);
        assertEquals(2, calls.size()); // overlap + tail/index/EOF in one request
        int before = calls.size();
        assertArrayEquals(Arrays.copyOfRange(f, (int)p.indexOffset, f.length), all(p.open("bytes=" + p.indexOffset + "-", source, false)));
        assertEquals(before, calls.size());
    }
    @Test public void verifiedInitialStreamIsReusedWithoutReopeningZero() throws Exception {
        byte[] f = file(true); List<String> calls = new ArrayList<>(); Object[] initial = raw(f);
        SizedIsoMedia p = SizedIsoMedia.inspect(initial, source(f, calls)); int count = calls.size();
        assertArrayEquals(f, all(p.decorate(initial, "bytes=0-"))); assertEquals(count, calls.size());
        assertFalse(calls.stream().anyMatch(r -> r.startsWith("bytes=0-")));
    }
    @Test public void boundedRangesAreClampedEvenIfProviderSendsToEOF() throws Exception {
        byte[] f = file(false); SizedIsoMedia p = SizedIsoMedia.inspect(raw(f), source(f, new ArrayList<>()));
        List<String> calls = new ArrayList<>();
        assertArrayEquals(Arrays.copyOfRange(f, 9000, 9017), all(p.open("bytes=9000-9016", source(f, calls), false)));
        assertEquals(Collections.singletonList("bytes=8192-"), calls); // bounded chunk alignment
    }
    @Test public void eofAndHeadDoNotInvokeProvider() throws Exception {
        byte[] f = file(true); SizedIsoMedia p = SizedIsoMedia.inspect(raw(f), source(f, new ArrayList<>()));
        PrefixedIsoMedia.Source never = r -> { throw new AssertionError("provider must not be called"); };
        assertEquals(416, p.open("bytes=" + f.length + "-", never, false)[0]);
        assertEquals(416, p.open("bytes=9-3", never, false)[0]);
        assertEquals(206, p.open("bytes=0-", never, true)[0]);
    }

    @Test public void continuousReaderOwnsOneExactStreamWithoutBackgroundReadAhead() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        AtomicBoolean closed=new AtomicBoolean();java.util.concurrent.atomic.AtomicInteger reads=new java.util.concurrent.atomic.AtomicInteger();
        List<String> calls=new ArrayList<>();
        Object[] result=p.open("bytes=9000-9018",r->{
            calls.add(r);
            return new Object[]{206,"video/mp4",new ByteArrayInputStream(Arrays.copyOfRange(f,9000,f.length)) {
                @Override public synchronized int read(byte[] b,int off,int len) {reads.incrementAndGet();return super.read(b,off,len);}
                @Override public void close() {closed.set(true);}
            }};
        },false,true);
        assertEquals(0,reads.get());assertEquals(Collections.singletonList("bytes=9000-"),calls);
        assertArrayEquals(Arrays.copyOfRange(f,9000,9019),all(result));assertTrue(closed.get());assertEquals(1,reads.get());
    }

    @Test public void continuousReaderStillUsesTailProofAndRejectsOutOfBounds() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        PrefixedIsoMedia.Source never=r->{throw new AssertionError("no upstream request expected");};
        assertEquals(416,p.open("bytes="+f.length+"-",never,false,true)[0]);
        assertEquals(206,p.open("bytes=0-",never,true,true)[0]);
        assertArrayEquals(Arrays.copyOfRange(f,(int)p.indexOffset,f.length),all(p.open("bytes="+p.indexOffset+"-",never,false,true)));
    }

    @Test public void verifiedReadDoesNotReplayAnHtmlLoginDocument() throws Exception {
        byte[] file = file(true);
        SizedIsoMedia media = SizedIsoMedia.inspect(raw(file), source(file, new ArrayList<>()));
        List<String> calls = new ArrayList<>();
        try {
            media.open("bytes=9000-", range -> {
                calls.add(range);
                return new Object[]{200, "text/html", new ByteArrayInputStream("<html>Login</html>".getBytes())};
            }, false, true);
            fail("HTML must not be served as media");
        } catch (MediaProbeBudget.ResponseFailure rejection) {
            assertEquals("non_media_response", rejection.terminalReason());
        } finally { media.releaseCache(); }
        assertEquals(Collections.singletonList("bytes=9000-"), calls);
    }

    @Test public void seekProofDoesNotReplayASuccessfulNonMediaResponse() throws Exception {
        byte[] file = file(false);
        SizedIsoMedia.PendingProof[] pending = new SizedIsoMedia.PendingProof[1];
        assertNull(SizedIsoMedia.inspect(raw(file), range -> { throw new AssertionError(); },
                System.nanoTime(), ignored -> {}, value -> pending[0] = value, true));
        List<String> calls = Collections.synchronizedList(new ArrayList<>());
        try {
            pending[0].verify(range -> {
                calls.add(range);
                return new Object[]{200, "application/json", new ByteArrayInputStream(new byte[]{'{', '}'})};
            }, ignored -> {});
            fail("a JSON response cannot prove a media range");
        } catch (java.util.concurrent.ExecutionException rejected) {
            int mdat = file.length - 24008;
            assertEquals(Collections.singletonList("bytes=" + mdat + "-" + (mdat + 15)), calls);
            assertEquals("non_media_response", ((MediaProbeBudget.ResponseFailure) rejected.getCause()).terminalReason());
            assertFalse(SizedIsoMedia.canRetryProof(rejected));
        }
    }

    @Test public void changedRangeIsTerminalDuringProbeAndNotRequestedAgain() throws Exception {
        List<String> calls = Collections.synchronizedList(new ArrayList<>());
        try {
            MediaProbeBudget.read(range -> {
                calls.add(range);
                return new Object[]{206, "video/mp4", new ByteArrayInputStream(new byte[3]),
                        Map.of("Content-Range", "bytes 1-3/20")};
            }, 2, 3, false, System.nanoTime() + TimeUnit.SECONDS.toNanos(5));
            fail("a changed range must not be used");
        } catch (java.util.concurrent.ExecutionException rejected) {
            assertEquals(Collections.singletonList("bytes=2-4"), calls);
            assertEquals("invalid_range_response", ((MediaProbeBudget.ResponseFailure) rejected.getCause()).terminalReason());
        }
    }

    @Test public void changedRangeIsTerminalDuringVerifiedRead() throws Exception {
        for (String header : Arrays.asList("bytes 1-19/20", "bytes 2-19/21", "malformed")) {
            Object[] response = {206, "video/mp4", new ByteArrayInputStream(new byte[18]), Map.of("Content-Range", header)};
            MediaProbeBudget.ResponseFailure rejection = assertThrows(MediaProbeBudget.ResponseFailure.class,
                    () -> SizedIsoMedia.validateRange(response, 2, 20));
            assertEquals("invalid_range_response", rejection.terminalReason());
        }
    }

    @Test public void continuousReaderPreservesAuthAndWaitsForHostRetry() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        for(int status:new int[]{200,401,403,502,503}) {
            java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
            try {p.open("bytes=9000-",r->{calls.incrementAndGet();return new Object[]{status,"text/plain",new ByteArrayInputStream(new byte[0])};},false,true);fail();}
            catch(MediaProbeBudget.ResponseFailure expected){
                assertEquals(status,expected.status);
                assertEquals(status >= 500, expected.retryable);
            }
            assertEquals(1, calls.get());
        }
        List<String> offsets = new ArrayList<>();
        PrefixedIsoMedia.Source healthy = source(f, new ArrayList<>());
        PrefixedIsoMedia.Source recovering = range -> {
            offsets.add(range);
            return offsets.size() == 1 ? new Object[]{200, "text/plain", new ByteArrayInputStream(new byte[0])}
                    : healthy.open(range);
        };
        MediaProbeBudget.ResponseFailure rejected = assertThrows(MediaProbeBudget.ResponseFailure.class,
                () -> p.open("bytes=9000-9023", recovering, false, true));
        assertEquals("non_media_response", rejected.terminalReason());
        assertEquals(1, offsets.size());
        Object[] response = p.open("bytes=9000-9023", recovering, false, true);
        assertEquals(Arrays.asList("bytes=9000-", "bytes=9000-"), offsets);
        assertArrayEquals(Arrays.copyOfRange(f, 9000, 9024), all(response));
        p.releaseCache();
    }
    @Test public void validHeadersAndUnrelatedFormatsGetNoNetworkProbes() throws Exception {
        byte[] f = file(true);
        for (Object[] initial : new Object[][]{
                new Object[]{206,"video/mp4",new ByteArrayInputStream(f),Map.of("Content-Range","bytes 0-100/101")},
                new Object[]{200,"video/mp4",new ByteArrayInputStream(f)}, raw(new byte[100]),
                new Object[]{206,"video/webm",new ByteArrayInputStream(f)}}) {
            assertNull(SizedIsoMedia.inspect(initial, r -> { throw new AssertionError(); }));
        }
    }
    @Test public void ignoredRangesNeverAuthorizeRepair() throws Exception {
        byte[] f = file(true); Object[] initial = raw(f);
        assertNull(SizedIsoMedia.inspect(initial, r -> raw(f))); assertArrayEquals(f, all(initial));
    }
    @Test public void atomSizeAloneNeverProvesEOF() throws Exception {
        byte[] f = join(file(false), new byte[SizedIsoMedia.MAX_TRAILER + 1]); Object[] initial = raw(f);
        assertNull(SizedIsoMedia.inspect(initial, source(f, new ArrayList<>()))); assertArrayEquals(f, all(initial));
    }
    @Test public void textErrorAtTailDoesNotBecomeMediaLength() throws Exception {
        byte[] f = file(true); Object[] initial = raw(f); PrefixedIsoMedia.Source valid = source(f,new ArrayList<>());
        assertNull(SizedIsoMedia.inspect(initial, r -> r.equals("bytes=4096-8191") ? valid.open(r)
                : new Object[]{200,"text/plain",new ByteArrayInputStream("temporary error".getBytes())}));
        assertArrayEquals(f, all(initial));
    }
    @Test public void unknownSizeAndOverflowAreRejected() throws Exception {
        for (long size : new long[]{0, Long.MAX_VALUE}) {
            byte[] f = file(true); ByteBuffer.wrap(f,24,4).putInt(size == 0 ? 0 : 1);
            if (size != 0) ByteBuffer.wrap(f,32,8).putLong(size);
            assertNull(SizedIsoMedia.inspect(raw(f), source(f,new ArrayList<>())));
        }
    }
    @Test public void truncatedIndexDoesNotProveLength() throws Exception {
        byte[] full = file(true), shortFile = Arrays.copyOf(full,full.length-20);
        assertNull(SizedIsoMedia.inspect(raw(shortFile),source(shortFile,new ArrayList<>())));
    }
    @Test public void changedResponseIsClosedAndRejected() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));AtomicBoolean closed=new AtomicBoolean();
        InputStream bad=new ByteArrayInputStream(f){@Override public void close(){closed.set(true);}};
        try {p.open("bytes=9000-",r->new Object[]{200,"text/plain",bad},false);fail();} catch(IOException expected){}
        assertTrue(closed.get());
    }
    @Test public void truncatedVerifiedBodyFailsRatherThanSilentlyEndingPlayback() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        try {all(p.open("bytes=1-",r->raw(new byte[16]),false));fail();}catch(EOFException expected){}
    }
    @Test public void wholeBudgetIncludesOriginalHeaderReadAndClosesOnTimeout() throws Exception {
        AtomicBoolean closed=new AtomicBoolean();InputStream stalled=new InputStream(){
            @Override public int read() throws IOException {while(!closed.get()){try{Thread.sleep(5);}catch(InterruptedException e){throw new IOException(e);}}throw new IOException("closed");}
            @Override public void close(){closed.set(true);}
        };
        long begin=System.nanoTime();
        try {SizedIsoMedia.inspect(new Object[]{206,"video/mp4",stalled},r->{throw new AssertionError();},
                begin-TimeUnit.SECONDS.toNanos(24)+TimeUnit.MILLISECONDS.toNanos(80),s->{});fail();}catch(IOException expected){}
        assertTrue(closed.get());assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime()-begin)<1000);
    }
    @Test public void evictedIndexRetainsProofAndRefetchesOnlyItsOwnRange() throws Exception {
        byte[] f=file(true); List<String> calls=new ArrayList<>();
        SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,calls)); assertNotNull(p);
        p.releaseCache(); assertNull(p.cachedTail()); int before=calls.size();
        assertArrayEquals(Arrays.copyOfRange(f,(int)p.indexOffset,f.length),all(p.open("bytes="+p.indexOffset+"-",source(f,calls),false)));
        assertEquals(before+1,calls.size()); assertTrue(SizedIsoMedia.retainedBytes()<=32*1024*1024);
    }

    @Test public void serviceUnavailableDuringProofAndReopenIsRetriedOnce() throws Exception {
        byte[] f=file(true); PrefixedIsoMedia.Source valid=source(f,new ArrayList<>());
        java.util.concurrent.atomic.AtomicInteger tail=new java.util.concurrent.atomic.AtomicInteger();
        SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),r -> {
            if(!r.equals("bytes=4096-8191") && tail.getAndIncrement()==0)
                return new Object[]{503,"text/plain",new ByteArrayInputStream("temporary failure".getBytes())};
            return valid.open(r);
        });
        assertNotNull(p);assertEquals(2,tail.get());
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        assertArrayEquals(Arrays.copyOfRange(f,9000,9019),all(p.open("bytes=9000-9018",r -> calls.getAndIncrement()==0
                ? new Object[]{503,"text/plain",new ByteArrayInputStream("temporary failure".getBytes())} : valid.open(r),false)));
        assertEquals(2,calls.get());
    }

    @Test public void authorizationFailureIsNeverRetriedOrTreatedAsEOF() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        try {p.open("bytes=9000-",r->{calls.incrementAndGet();return new Object[]{403,"text/plain",new ByteArrayInputStream(new byte[0])};},false);fail();}
        catch(MediaProbeBudget.ResponseFailure expected){assertEquals(403,expected.status);assertFalse(expected.retryable);
            assertTrue(BridgeProxyFailure.diagnostic(expected).contains("upstreamHTTP=403"));}
        assertEquals(1,calls.get());
    }

    @Test public void successfulStatusWithErrorTextIsNotReplayedAndHasSafeReason() throws Exception {
        byte[] f=file(true);SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),source(f,new ArrayList<>()));
        java.util.concurrent.atomic.AtomicInteger calls=new java.util.concurrent.atomic.AtomicInteger();
        try {p.open("bytes=9000-",r->{calls.incrementAndGet();return new Object[]{200,"text/plain",new ByteArrayInputStream("private diagnostic".getBytes())};},false);fail();}
        catch(MediaProbeBudget.ResponseFailure expected){String reason=BridgeProxyFailure.diagnostic(expected);
            assertEquals(200,expected.status);assertFalse(expected.retryable);
            assertTrue(reason.contains("non_media_response"));assertFalse(reason.contains("private"));}
        assertEquals(1,calls.get());
    }

    @Test public void successfulStatusWithErrorTextDuringProofIsNotReplayed() throws Exception {
        byte[] f=file(true);PrefixedIsoMedia.Source valid=source(f,new ArrayList<>());
        java.util.concurrent.atomic.AtomicInteger tail=new java.util.concurrent.atomic.AtomicInteger();
        SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),r->{
            if(r.equals("bytes=4096-8191"))return valid.open(r);
            tail.incrementAndGet();
            return new Object[]{200,"text/plain",new ByteArrayInputStream("source action failed".getBytes())};
        });
        assertNull(p);assertEquals(1,tail.get());
    }

    @Test public void independentOverlapAndTailReadsDoNotSerialize() throws Exception {
        byte[] f=file(true);PrefixedIsoMedia.Source valid=source(f,new ArrayList<>());
        java.util.concurrent.CountDownLatch both=new java.util.concurrent.CountDownLatch(2);
        SizedIsoMedia p=SizedIsoMedia.inspect(raw(f),r->{both.countDown();
            if(!both.await(2,TimeUnit.SECONDS))throw new IOException("Independent probe was serialized");
            return valid.open(r);});
        assertNotNull(p);assertEquals(f.length,p.length);
    }

    private static SizedIsoMedia.PendingProof sequentialProof(byte[] file) throws Exception {
        SizedIsoMedia.PendingProof[] pending = new SizedIsoMedia.PendingProof[1];
        assertNull(SizedIsoMedia.inspect(raw(file), range -> { throw new AssertionError(); },
                System.nanoTime(), ignored -> {}, value -> pending[0] = value, true));
        assertNotNull(pending[0]);
        return pending[0];
    }

    private static IllegalStateException providerFailure(Throwable cause, boolean reflected) {
        Throwable inner = reflected
                ? new BridgeProxyFailure("jarInvocation", new java.lang.reflect.InvocationTargetException(cause))
                : new IllegalStateException("Spider proxy failed", cause);
        return new IllegalStateException("Provider proxy network operation failed", inner);
    }

    @Test public void wrappedProviderTimeoutCanRecoverInsideOneSeek() throws Exception {
        byte[] file = file(false);
        for (boolean reflected : new boolean[]{false, true}) {
            List<String> calls = Collections.synchronizedList(new ArrayList<>());
            PrefixedIsoMedia.Source healthy = source(file, calls);
            SizedIsoMedia media = sequentialProof(file).verify(range -> {
                if (calls.isEmpty()) {
                    calls.add(range);
                    throw providerFailure(new java.net.SocketTimeoutException(), reflected);
                }
                return healthy.open(range);
            }, ignored -> {});
            assertNotNull(media);
            assertEquals(5, calls.size());
            assertEquals(calls.get(0), calls.get(1));
            media.releaseCache();
        }
    }

    @Test public void wrappedErrorsShareOneSeekRetryWithoutReplayingTerminalFailures() throws Exception {
        byte[] file = file(false);
        for (Exception cause : new Exception[]{new EOFException(), new java.net.SocketTimeoutException(),
                new java.net.UnknownHostException(), new javax.net.ssl.SSLException("fixture"),
                new IllegalStateException("timeout"), new InterruptedException()}) {
            List<String> calls = Collections.synchronizedList(new ArrayList<>());
            Exception failure = assertThrows(java.util.concurrent.ExecutionException.class, () ->
                    sequentialProof(file).verify(range -> {
                        calls.add(range);
                        throw providerFailure(cause, true);
                    }, ignored -> {}));
            boolean temporary = cause instanceof EOFException || cause instanceof java.net.SocketTimeoutException;
            assertEquals(temporary ? 2 : 1, calls.size());
            assertEquals(temporary, SizedIsoMedia.canRetryProof(failure));
        }
    }

    @Test public void onlyExhaustedTemporaryProofCanBeRetriedByTheNextSeek() throws Exception {
        byte[] file = file(false);
        for (int status : new int[]{200, 401, 503}) {
            BridgeMediaSessionRegistry.Session session = new BridgeMediaSessionRegistry.Session(
                    "fixture", "https://example.invalid/media", Collections.emptyMap(), null);
            SizedIsoMedia.PendingProof pending = sequentialProof(file);
            session.pendingIsoProof = pending;
            try (MediaRequestLifetime lifetime = new MediaRequestLifetime(null, null, false)) {
                List<String> calls = Collections.synchronizedList(new ArrayList<>());
                BridgeServer.SeekProof result = BridgeServer.SeekProof.verify(session, session.upstreamFingerprint, lifetime,
                        range -> {
                            calls.add(range);
                            return new Object[]{status, "text/plain", new ByteArrayInputStream(new byte[0])};
                        }, ignored -> {});
                assertEquals(status == 503 ? 503 : 409, result.status);
                assertEquals(status == 503 ? 2 : 1, calls.size());
                assertSame(status == 503 ? pending : null, session.pendingIsoProof);
                assertNull(result.media);
                assertNull(session.sizedIso);
            }
        }
    }

    @Test public void abortedProofLeavesPendingForTheNextConnection() throws Exception {
        byte[] file = file(false);
        BridgeMediaSessionRegistry.Session session = new BridgeMediaSessionRegistry.Session(
                "fixture", "https://example.invalid/media", Collections.emptyMap(), null);
        SizedIsoMedia.PendingProof pending = sequentialProof(file);
        session.pendingIsoProof = pending;
        try (PipedInputStream request = new PipedInputStream(); PipedOutputStream client = new PipedOutputStream(request);
             java.net.Socket socket = new java.net.Socket();
             MediaRequestLifetime lifetime = new MediaRequestLifetime(socket, request, true)) {
            java.util.concurrent.CountDownLatch gone = new java.util.concurrent.CountDownLatch(1);
            lifetime.attach(gone::countDown);
            List<String> calls = Collections.synchronizedList(new ArrayList<>());
            BridgeServer.SeekProof result = BridgeServer.SeekProof.verify(session, session.upstreamFingerprint, lifetime,
                    range -> {
                        calls.add(range);
                        client.close();
                        assertTrue(gone.await(2, TimeUnit.SECONDS));
                        lifetime.checkConnected();
                        throw new AssertionError("disconnected proof must stop");
                    }, ignored -> {});
            assertTrue(lifetime.isDisconnected());
            assertEquals(1, calls.size());
            assertNull(result.media);
            assertSame(pending, session.pendingIsoProof);
            assertNull(session.sizedIso);
        }
        try (MediaRequestLifetime next = new MediaRequestLifetime(null, null, false)) {
            BridgeServer.SeekProof result = BridgeServer.SeekProof.verify(session, session.upstreamFingerprint, next,
                    source(file, new ArrayList<>()), ignored -> {});
            assertEquals(206, result.status);
            assertNotNull(result.media);
            assertSame(result.media, session.sizedIso);
            assertNull(session.pendingIsoProof);
            result.media.releaseCache();
        }
    }

    @Test public void lateSuccessCannotCommitAfterCallerDisconnects() throws Exception {
        byte[] file = file(false);
        BridgeMediaSessionRegistry.Session session = new BridgeMediaSessionRegistry.Session(
                "fixture", "https://example.invalid/media", Collections.emptyMap(), null);
        SizedIsoMedia.PendingProof pending = sequentialProof(file);
        session.pendingIsoProof = pending;
        try (PipedInputStream request = new PipedInputStream(); PipedOutputStream client = new PipedOutputStream(request);
             java.net.Socket socket = new java.net.Socket();
             MediaRequestLifetime lifetime = new MediaRequestLifetime(socket, request, true)) {
            java.util.concurrent.CountDownLatch gone = new java.util.concurrent.CountDownLatch(1);
            lifetime.attach(gone::countDown);
            PrefixedIsoMedia.Source healthy = source(file, new ArrayList<>());
            String last = "bytes=" + (file.length - 4096 + 512) + "-" + (file.length - 4096 + 1023);
            BridgeServer.SeekProof result = BridgeServer.SeekProof.verify(session, session.upstreamFingerprint, lifetime,
                    range -> {
                        Object[] value = healthy.open(range);
                        if (last.equals(range)) {
                            client.close();
                            assertTrue(gone.await(2, TimeUnit.SECONDS));
                        }
                        return value;
                    }, ignored -> {});
            assertTrue(lifetime.isDisconnected());
            assertNull(result.media);
            assertSame(pending, session.pendingIsoProof);
            assertNull(session.sizedIso);
        }
    }

    @Test public void userSeekRechecksTemporaryFailureSeriallyAndProvesTheSameFile() throws Exception {
        byte[] file = file(false);
        List<String> calls = new ArrayList<>();
        PrefixedIsoMedia.Source valid = source(file, calls);
        SizedIsoMedia.PendingProof[] pending = new SizedIsoMedia.PendingProof[1];
        Object[] initial = raw(file);
        assertNull(SizedIsoMedia.inspect(initial, r -> r.equals("bytes=4096-8191")
                ? new Object[]{503, "text/plain", new ByteArrayInputStream(new byte[]{1})} : valid.open(r),
                System.nanoTime(), ignored -> {}, value -> pending[0] = value));
        assertNotNull(pending[0]);
        assertArrayEquals(file, all(initial));
        calls.clear();
        AtomicBoolean firstTailSample = new AtomicBoolean(true);
        String tailSample = "bytes=" + (file.length - 4096 + 512) + "-" + (file.length - 4096 + 1023);
        SizedIsoMedia confirmed = pending[0].verify(range -> {
            if (range.equals(tailSample) && firstTailSample.getAndSet(false)) {
                return new Object[]{503, "text/plain", new ByteArrayInputStream(new byte[0])};
            }
            return valid.open(range);
        }, ignored -> {});
        assertNotNull(confirmed);
        assertFalse(firstTailSample.get());
        assertEquals(file.length, confirmed.length);
        assertEquals("bytes=4096-8191", calls.get(1));
        assertEquals(4, calls.size());
        assertFalse(calls.contains("bytes=0-"));
        confirmed.releaseCache();
        assertNull(pending[0].verify(r -> r.equals("bytes=4096-8191") ? raw(new byte[4096]) : valid.open(r), ignored -> {}));
    }

    @Test public void deniedOrInvalidRangesAreNotOfferedAsPendingSeeks() throws Exception {
        for (int status : new int[]{200, 401, 403, 404}) {
            byte[] file = file(true);
            PrefixedIsoMedia.Source valid = source(file, new ArrayList<>());
            assertNull(SizedIsoMedia.inspect(raw(file), r -> r.equals("bytes=4096-8191")
                    ? valid.open(r) : new Object[]{status, "text/plain", new ByteArrayInputStream(new byte[0])},
                    System.nanoTime(), ignored -> {}, ignored -> fail("authorization must not be retried")));
        }
    }

}
