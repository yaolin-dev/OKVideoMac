package com.okvideomac.dexbridge;

import android.app.Activity;
import android.content.Intent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import androidx.test.platform.app.InstrumentationRegistry;
import com.github.catvod.Runtime;
import junit.framework.TestCase;
import org.json.JSONObject;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public final class FongMiStructuredDialogTest extends TestCase {
    private Activity owner;
    private BridgeDialogWindowTracker tracker;
    private CompletableFuture<String> pending;

    @Override protected void setUp() throws Exception {
        super.setUp();
        android.app.Instrumentation i=InstrumentationRegistry.getInstrumentation();
        owner=i.startActivitySync(new Intent(i.getTargetContext(),BridgeDialogFixtureActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        Runtime.setActivity(()->owner);
        tracker=new BridgeDialogWindowTracker(owner,"structured-fixture");
    }

    @Override protected void tearDown() throws Exception {
        if(pending!=null&&!pending.isDone()) pending.cancel(true);
        ui(()->owner.finish());
        InstrumentationRegistry.getInstrumentation().waitForIdleSync();
        tracker.release();
        Runtime.setActivity(()->{
            android.content.Context context=BridgeActivity.hostContext();
            return context instanceof Activity?(Activity)context:null;
        });
        super.tearDown();
    }

    public void testUnicodeValidationSelectAndMultiselectValues() throws Exception {
        pending=Runtime.dialog("{\"title\":\"输入验证\",\"qrcode\":\"https://example.invalid/中文\",\"qrcodeSize\":100,"+
                "\"inputs\":[{\"name\":\"text\",\"required\":true,\"minLength\":2,\"maxLength\":2,\"value\":\"😀\"},"+
                "{\"name\":\"choice\",\"type\":\"select\",\"value\":\"x\",\"options\":[{\"value\":\"x\",\"label\":\"选项\"}]},"+
                "{\"name\":\"many\",\"type\":\"multiselect\",\"value\":[\"b\",\"a\"],\"options\":[{\"value\":\"a\"},{\"value\":\"b\"}]}]}",null);
        View root=root();
        if ("true".equals(InstrumentationRegistry.getArguments().getString("capture"))) {
            InstrumentationRegistry.getInstrumentation().waitForIdleSync();
            android.os.SystemClock.sleep(400); // Let the window's compositor animation settle.
            android.app.UiAutomation automation=InstrumentationRegistry.getInstrumentation().getUiAutomation();
            android.view.accessibility.AccessibilityNodeInfo active=null;
            long deadline=android.os.SystemClock.uptimeMillis()+3000;
            // Accessibility's first connection can lag behind the visible window.
            while(android.os.SystemClock.uptimeMillis()<deadline) {
                active=automation.getRootInActiveWindow();
                if(active!=null&&owner.getPackageName().contentEquals(active.getPackageName())) break;
                android.os.SystemClock.sleep(100);
            }
            assertNotNull("The fixture must own a visible window before capture",active);
            assertEquals("Refusing to capture another application's window",owner.getPackageName(),String.valueOf(active.getPackageName()));
            AtomicReference<Boolean> focused=new AtomicReference<>(false);
            ui(()->focused.set(root.hasWindowFocus()));
            assertTrue("The structured dialog must have window focus before capture",focused.get());
            android.graphics.Bitmap screenshot=automation.takeScreenshot();
            assertNotNull(screenshot);
            java.io.File output=new java.io.File(owner.getFilesDir(),"structured-dialog.png");
            try(java.io.FileOutputStream stream=new java.io.FileOutputStream(output)){assertTrue(screenshot.compress(android.graphics.Bitmap.CompressFormat.PNG,100,stream));}
        }
        click(root,android.R.id.button1);
        InstrumentationRegistry.getInstrumentation().waitForIdleSync(); assertFalse(pending.isDone());
        List<EditText> fields=new ArrayList<>(); ui(()->fields(root,fields)); assertEquals(3,fields.size());
        ui(()->fields.get(0).setText("😀中")); click(root,android.R.id.button1);
        JSONObject value=new JSONObject(pending.get(3,TimeUnit.SECONDS)).getJSONObject("values");
        assertEquals("😀中",value.getString("text"));assertEquals("x",value.getString("choice"));
        assertEquals("a",value.getJSONArray("many").getString(0));assertEquals("b",value.getJSONArray("many").getString(1));
    }

    public void testNonclosingCallbackPatchesValuesErrorsAndCompletes() throws Exception {
        AtomicInteger count=new AtomicInteger();
        pending=Runtime.dialog("{\"inputs\":[{\"name\":\"ticket\"}],\"buttons\":[{\"id\":\"next\",\"label\":\"Next\",\"close\":false}]}", event->{
            int n=count.incrementAndGet();
            return CompletableFuture.completedFuture(n==1?"{\"message\":\"Updated\",\"values\":{\"ticket\":\"ok\"},\"errors\":{\"ticket\":\"Retry\"}}":"{\"close\":true,\"errors\":{\"ticket\":null}}");
        });
        View root=root();click(root,android.R.id.button1);InstrumentationRegistry.getInstrumentation().waitForIdleSync();
        assertFalse(pending.isDone());assertEquals(1,count.get());
        click(root,android.R.id.button1);
        assertEquals("ok",new JSONObject(pending.get(3,TimeUnit.SECONDS)).getJSONObject("values").getString("ticket"));
        assertEquals(2,count.get());
    }

    public void testCancelClosesWindowAndCancelsPendingCallback() throws Exception {
        CompletableFuture<String> action=new CompletableFuture<>();
        pending=Runtime.dialog("{\"buttons\":[{\"id\":\"wait\",\"label\":\"Wait\",\"close\":false}]}",event->action);
        click(root(),android.R.id.button1); pending.cancel(true);
        InstrumentationRegistry.getInstrumentation().waitForIdleSync();
        assertTrue(action.isCancelled()); assertTrue(tracker.snapshot().stack.isEmpty());
    }

    public void testOwnerDestructionCompletesDismissal() throws Exception {
        pending=Runtime.dialog("{\"message\":\"Owned window\"}",null);root();
        ui(()->owner.finish()); assertNull(pending.get(3,TimeUnit.SECONDS));
    }

    public void testInvalidChoiceDoesNotOpenWindow() throws Exception {
        pending=Runtime.dialog("{\"inputs\":[{\"name\":\"x\",\"type\":\"select\",\"options\":[{\"value\":\"a\"},{\"value\":\"a\"}]}]}",null);
        try{pending.get(3,TimeUnit.SECONDS);fail("Duplicate choice must fail");}
        catch(ExecutionException expected){assertTrue(expected.getCause() instanceof IllegalArgumentException);}
        assertTrue(tracker.snapshot().stack.isEmpty());
    }

    public void testBlockingSpiderDialogRunsCallbackOnCallingWorker() throws Exception {
        ExecutorService worker=Executors.newSingleThreadExecutor();
        AtomicReference<Thread> caller=new AtomicReference<>(),callback=new AtomicReference<>();
        try {
            Future<JSONObject> result=worker.submit(()->{
                caller.set(Thread.currentThread());
                try(com.github.catvod.utils.Dialog dialog=new com.github.catvod.utils.Dialog()) {
                    return dialog.show(new JSONObject("{\"message\":\"Worker callback\"}"),event->{callback.set(Thread.currentThread());return new JSONObject().put("close",true);});
                }
            });
            click(root(),android.R.id.button1);
            assertEquals("ok",result.get(3,TimeUnit.SECONDS).getString("button")); assertSame(caller.get(),callback.get());
        } finally {worker.shutdownNow();}
    }

    private View root() throws Exception {
        for(int attempt=0;attempt<150;attempt++){
            BridgeDialogWindowTracker.WindowEntry window=tracker.snapshot().topWindow();
            if(window!=null)return window.memberRoots.get(0);
            if(pending!=null&&pending.isDone())pending.get(1,TimeUnit.SECONDS);
            Thread.sleep(20);
        }
        throw new AssertionError("Dialog window did not appear");
    }
    private void click(View root,int id){ui(()->{View button=root.findViewById(id);assertNotNull(button);assertTrue(button.performClick());});}
    private void ui(Runnable action){InstrumentationRegistry.getInstrumentation().runOnMainSync(action);}
    private void fields(View view,List<EditText> result){if(view instanceof EditText)result.add((EditText)view);if(view instanceof ViewGroup)for(int i=0;i<((ViewGroup)view).getChildCount();i++)fields(((ViewGroup)view).getChildAt(i),result);}
}
