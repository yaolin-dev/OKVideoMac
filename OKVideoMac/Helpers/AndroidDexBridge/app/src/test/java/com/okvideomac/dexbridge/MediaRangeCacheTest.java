package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.*;
public class MediaRangeCacheTest {
 @Test public void disconnectCancelsBlockedCaptureWithoutPublishingLateBytes()throws Exception{
  Object owner=new Object();CountDownLatch entered=new CountDownLatch(1),closed=new CountDownLatch(1);
  ExecutorService reader=Executors.newSingleThreadExecutor();
  InputStream source=new InputStream(){
   public int read(){throw new AssertionError();}
   public int read(byte[] b,int off,int len)throws IOException{
    entered.countDown();try{if(!closed.await(2,TimeUnit.SECONDS))throw new IOException("close blocked");}
    catch(InterruptedException e){throw new InterruptedIOException();}
    b[off]=42;return 1;
   }
   public void close(){closed.countDown();}
  };
  InputStream capture=MediaRangeCache.capture(owner,0,source);
  try{
   Future<?> pending=reader.submit(()->{try{capture.read();fail("late data must not escape cancellation");}catch(IOException expected){}});
   assertTrue(entered.await(1,TimeUnit.SECONDS));capture.close();pending.get(2,TimeUnit.SECONDS);
   assertNull(MediaRangeCache.prefix(owner,0,100));
  }finally{capture.close();reader.shutdownNow();MediaRangeCache.clear(owner);}
 }
 @Test public void sparseRegionsAndOwnersRemainIndependent(){
  Object a=new Object(),b=new Object();MediaRangeCache.put(a,100,new byte[]{1,2,3});MediaRangeCache.put(a,900000,new byte[]{4,5,6});MediaRangeCache.put(b,100,new byte[]{9});
  assertArrayEquals(new byte[]{2,3},MediaRangeCache.prefix(a,101,999));assertArrayEquals(new byte[]{4},MediaRangeCache.prefix(a,900000,900000));assertNull(MediaRangeCache.prefix(a,500,600));assertArrayEquals(new byte[]{9},MediaRangeCache.prefix(b,100,100));
  MediaRangeCache.clear(a);assertNull(MediaRangeCache.prefix(a,100,102));assertNotNull(MediaRangeCache.prefix(b,100,100));MediaRangeCache.clear(b);
 }
 @Test public void partialCloseRetainsOnlyReadBytesAndClosesSource()throws Exception{
  Object owner=new Object();AtomicInteger closed=new AtomicInteger();InputStream source=new ByteArrayInputStream(new byte[]{1,2,3,4}){@Override public void close(){closed.incrementAndGet();}};
  InputStream stream=MediaRangeCache.capture(owner,10,source);assertEquals(1,stream.read());assertEquals(2,stream.read());stream.close();stream.close();
  assertEquals(1,closed.get());assertArrayEquals(new byte[]{1,2},MediaRangeCache.prefix(owner,10,100));assertNull(MediaRangeCache.prefix(owner,12,100));MediaRangeCache.clear(owner);
 }
 @Test public void longReadsRemainBoundedAndRetainExactBlocks()throws Exception{
  Object owner=new Object();byte[] b=new byte[MediaRangeCache.BLOCK*2+11];new Random(7).nextBytes(b);
  try(InputStream in=MediaRangeCache.capture(owner,123,new ByteArrayInputStream(b))){assertArrayEquals(b,in.readAllBytes());}
  assertArrayEquals(Arrays.copyOfRange(b,MediaRangeCache.BLOCK+5,MediaRangeCache.BLOCK+20),MediaRangeCache.prefix(owner,123+MediaRangeCache.BLOCK+5,123+MediaRangeCache.BLOCK+19));
  MediaRangeCache.clear(owner);
 }
 @Test public void cacheEvictsWithinGlobalByteBudget(){
  Object owner=new Object();for(int i=0;i<70;i++)MediaRangeCache.put(owner,(long)i*MediaRangeCache.BLOCK,new byte[MediaRangeCache.BLOCK]);
  assertTrue(MediaRangeCache.retainedBytes()<=MediaRangeCache.LIMIT);assertNull(MediaRangeCache.prefix(owner,0,100));assertNotNull(MediaRangeCache.prefix(owner,69L*MediaRangeCache.BLOCK,69L*MediaRangeCache.BLOCK+100));MediaRangeCache.clear(owner);
 }
 @Test public void tinyFragmentsCannotGrowMetadataWithoutBound(){
  Object owner=new Object();for(int i=0;i<1500;i++)MediaRangeCache.put(owner,i*100L,new byte[]{1});
  assertNull(MediaRangeCache.prefix(owner,0,0));assertNotNull(MediaRangeCache.prefix(owner,149900,149900));MediaRangeCache.clear(owner);
 }
 @Test public void closingUnopenedContinuationDoesNotStartNetwork()throws Exception{
  InputStream in=MediaRangeCache.lazy(()->{throw new AssertionError("closed continuation opened");});in.close();try{in.read();fail();}catch(IOException expected){}
 }
 @Test public void lazyFailurePreservesCauseAndNeverInventsEOF()throws Exception{
  IOException cause=new IOException("synthetic failure");InputStream in=MediaRangeCache.lazy(()->{throw cause;});try{in.read();fail();}catch(IOException e){assertSame(cause,e);}finally{in.close();}
 }
}
