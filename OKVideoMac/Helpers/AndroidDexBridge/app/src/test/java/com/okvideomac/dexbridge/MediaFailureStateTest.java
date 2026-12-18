package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.util.concurrent.atomic.AtomicLong;
public class MediaFailureStateTest {
 @Test public void lateCancelledReadCannotPoisonNewRange() {
  MediaFailureState state=new MediaFailureState(); long old=state.begin("root"), current=state.begin("root");
  state.record("root",old,"transport",0,false);assertNull(state.current());
  state.record("root",current,"transport",0,true);assertNull(state.current());
  state.record("root",current,"http",403,false);assertEquals(403,state.current().status);
  state.begin("root");assertNull(state.current());
 }
 @Test public void siblingSuccessDoesNotHideFailedSegmentAndExpiryIsMonotonic() {
  AtomicLong clock=new AtomicLong(1000);MediaFailureState state=new MediaFailureState(clock::get);
  long a=state.begin("video"),b=state.begin("audio");state.record("video",a,"http",410,false);
  state.record("audio",b,null,200,false);assertEquals(410,state.current().status);
  clock.addAndGet(90001);assertNull(state.current());
 }
 @Test public void headerRevisionAndBoundedResourcesRetireOldEvidence() {
  MediaFailureState state=new MediaFailureState();long a=state.begin("old");state.record("old",a,"http",401,false);
  for(int i=0;i<64;i++)state.begin("child"+i);assertNull(state.current());
  a=state.begin("new");state.record("new",a,"plugin",0,false);state.clear();assertNull(state.current());
 }
 @Test public void onlyTypedCausesAreClassifiedNeverProviderMessages() {
  assertEquals("timeout",MediaFailureState.transport(new RuntimeException(new java.net.SocketTimeoutException())));
  assertEquals("tls",MediaFailureState.transport(new javax.net.ssl.SSLException("fixture")));
  assertNull(MediaFailureState.transport(new RuntimeException("timeout 403 login membership")));
 }
 @Test public void onlyHostTerminalMediaReasonsCanStopNativeRetries() {
  for (String reason : new String[]{"non_media_response", "empty_playback_address", "invalid_range_response",
                                   "plugin", "unsupported", "dns", "tls"})
   assertEquals(reason, MediaFailureState.terminalReason(reason));
  for (String reason : new String[]{null, "http", "timeout", "transport", "untrusted\r\nvalue"})
   assertNull(MediaFailureState.terminalReason(reason));
 }
}
