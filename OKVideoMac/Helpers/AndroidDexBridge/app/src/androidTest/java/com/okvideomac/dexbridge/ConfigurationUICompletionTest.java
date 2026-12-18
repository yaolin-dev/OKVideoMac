package com.okvideomac.dexbridge;

import junit.framework.TestCase;
import org.json.JSONObject;
import java.util.UUID;

/** Synthetic protocol cases; no credentials, real providers or network required. */
public class ConfigurationUICompletionTest extends TestCase {
    private String begin(String kind) {
        String id = BridgeInteractionRegistry.begin(UUID.randomUUID().toString(), kind, "action");
        BridgeInteractionRegistry.observeOptionalUI(id);
        BridgeInteractionRegistry.configureUICompletion(id, true);
        return id;
    }
    private JSONObject returned(String id, Object result) {
        BridgeInteractionRegistry.prepareUIResult(id, result);
        return BridgeInteractionRegistry.invocationReturned(id);
    }
    private JSONObject show(String id) throws Exception {
        return BridgeInteractionRegistry.observeUI(id, new JSONObject().put("visible", true)
                .put("surfaceRequestScoped", true).put("surfaceInteractionID", id));
    }
    public void testEmptyLegacyResultsWaitForTheirDialog() throws Exception {
        for (Object value : new Object[]{null, JSONObject.NULL, "", "  ", "null", "{}", "[]", "{\"list\":[]}"}) {
            String id = begin("configuration");
            JSONObject state = returned(id, value);
            assertFalse(state.toString(), state.getBoolean("terminal"));
            assertEquals("awaitingProviderUI", state.getString("phase"));
            assertTrue(state.getBoolean("workerReturned"));
            assertEquals("awaitingUser", show(id).getString("phase"));
            assertFalse(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
        }
    }
    public void testNamedConfigurationPlaceholderDoesNotCloseDelayedDialog() throws Exception {
        String id = begin("configuration");
        JSONObject record = new JSONObject().put("vod_id", "synthetic-setting")
                .put("vod_name", "Synthetic setting").put("vod_play_url", JSONObject.NULL);
        JSONObject result = new JSONObject().put("url", JSONObject.NULL).put("list", new org.json.JSONArray().put(record));
        assertFalse(returned(id, result.toString()).getBoolean("terminal"));
        assertEquals("awaitingUser", show(id).getString("phase"));
    }
    public void testRequiredUIWaitsEvenWhenProviderReturnsText() throws Exception {
        for (String kind : new String[]{"authorization", "nativeSetting", "webSetting"}) {
            String id = begin(kind);
            assertTrue(BridgeInteractionRegistry.state(id).getBoolean("expectsProviderUI"));
            assertFalse(returned(id, "Preparing").getBoolean("terminal"));
            assertEquals("awaitingUser", show(id).getString("phase"));
        }
    }
    public void testRequiredUIReportsBoundedFailure() throws Exception {
        String id = begin("nativeSetting"); returned(id, null);
        JSONObject expired = BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE);
        assertEquals("failed", expired.getString("outcome"));
        assertEquals("configurationUIUnavailable", expired.getString("failureKind"));
        assertTrue(expired.getString("error").contains("60"));
        assertFalse(show(id).getBoolean("uiObserved"));
    }
    public void testSlowRequiredUIKeepsExactOwnerAndAcceptsLateDialog() throws Exception {
        String id = begin("authorization"); returned(id, null);
        long slow = System.nanoTime() + 16_000_000_000L;
        JSONObject state = BridgeInteractionRegistry.settleUIResult(id, slow);
        assertFalse(state.getBoolean("terminal")); assertTrue(state.getBoolean("uiStartupSlow"));
        assertEquals(id, BridgeInteractionRegistry.latestID());
        assertEquals("awaitingUser", show(id).getString("phase"));
        assertFalse(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
        assertFalse(BridgeInteractionRegistry.state(id).getBoolean("uiStartupSlow"));
    }
    public void testExplicitHostUIRequestAlsoReceivesSlowStartupGrace() throws Exception {
        String id = begin("configuration");
        BridgeInteractionRegistry.expectProviderUI(id);
        returned(id, "{\"opened\":true}");
        JSONObject state = BridgeInteractionRegistry.settleUIResult(id, System.nanoTime() + 16_000_000_000L);
        assertFalse(state.getBoolean("terminal")); assertTrue(state.getBoolean("uiStartupSlow"));
        assertEquals("awaitingUser", show(id).getString("phase"));
        assertFalse(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
    }
    public void testSlowWaitCancellationRejectsLateDialogAndCannotRestart() throws Exception {
        String id = begin("authorization"); returned(id, null);
        BridgeInteractionRegistry.settleUIResult(id, System.nanoTime() + 16_000_000_000L);
        BridgeInteractionRegistry.cancel(id);
        assertEquals("cancelled", show(id).getString("outcome"));
        BridgeInteractionRegistry.begin(id, "authorization", "action");
        assertTrue(BridgeInteractionRegistry.state(id).getBoolean("terminal"));
    }
    public void testUnknownSilentReturnIsNotConfirmedSuccess() throws Exception {
        String id = begin("configuration"); returned(id, "{}");
        JSONObject expired = BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE);
        assertTrue(expired.getBoolean("terminal"));
        assertEquals("unconfirmedReturn", expired.getString("completionSource"));
        assertFalse(expired.getBoolean("uiObserved"));
        assertFalse(expired.getBoolean("userConfirmed"));
    }
    public void testImmediateSettingsRetainTheirCompletion() throws Exception {
        for (String kind : new String[]{"command", "immediate", "toggle", "ordering"}) {
            String id = begin(kind);
            JSONObject state = returned(id, "");
            assertTrue(kind, state.getBoolean("terminal"));
            assertEquals("providerReturn", state.getString("completionSource"));
        }
    }
    public void testStructuredResultAndMessageDoNotWaitForMissingUI() throws Exception {
        for (String result : new String[]{"Done", "{\"msg\":\"Done\"}", "{\"list\":[{\"vod_id\":\"fixture\",\"vod_play_url\":\"Episode$https://media.example.test/sample.mp4\"}]}"}) {
            assertTrue(returned(begin("configuration"), result).getBoolean("terminal"));
        }
    }
    public void testBackgroundDetailsDoNotUseConfigurationDeadline() throws Exception {
        String id = BridgeInteractionRegistry.begin(UUID.randomUUID().toString(), "configuration", "detail");
        BridgeInteractionRegistry.observeOptionalUI(id);
        BridgeInteractionRegistry.configureUICompletion(id, false);
        assertTrue(returned(id, null).getBoolean("terminal"));
    }
    public void testExistingUIAndExternalHandoffRemainPending() throws Exception {
        String id = begin("configuration"); show(id);
        assertFalse(returned(id, "").getBoolean("terminal"));
        BridgeInteractionRegistry.observeUI(id, new JSONObject().put("visible", false));
        assertFalse(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
        id = begin("configuration"); returned(id, null);
        BridgeInteractionRegistry.observeUI(id, new JSONObject().put("visible", false)
            .put("surfaceDelegated", true).put("surfaceRequestScoped", true).put("surfaceInteractionID", id));
        assertFalse(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
        BridgeInteractionRegistry.observeUI(id, new JSONObject().put("visible", false));
        assertFalse("Returning from an external login must still await explicit completion",
                BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
    }
    public void testCancelledAndSupersededRequestsCannotAttachLateUI() throws Exception {
        String id = begin("configuration"); returned(id, null); BridgeInteractionRegistry.cancel(id);
        assertEquals("cancelled", show(id).getString("outcome"));
        String old = begin("configuration"); returned(old, null); String next = begin("configuration");
        assertEquals("superseded", show(old).getString("outcome"));
        assertEquals(next, BridgeInteractionRegistry.latestID());
        assertFalse(BridgeInteractionRegistry.state(next).getBoolean("uiObserved"));
    }
    public void testProviderFailureIsNeverReplacedByTimeout() throws Exception {
        String id = begin("configuration"); returned(id, null);
        BridgeInteractionRegistry.failed(id, "Synthetic request timed out");
        JSONObject state = BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE);
        assertEquals("failed", state.getString("outcome"));
        assertEquals("Synthetic request timed out", state.getString("error"));
    }
    public void testPollingCannotExtendOrPrematurelyExpireDeadline() throws Exception {
        String id = begin("configuration"); returned(id, null);
        for (int i = 0; i < 10; i++) {
            BridgeInteractionRegistry.observeUI(id, new JSONObject().put("visible", false));
            assertFalse(BridgeInteractionRegistry.settleUIResult(id, System.nanoTime()).getBoolean("terminal"));
            assertEquals("awaitingProviderUI", BridgeInteractionRegistry.state(id).getString("phase"));
        }
        assertTrue(BridgeInteractionRegistry.settleUIResult(id, Long.MAX_VALUE).getBoolean("terminal"));
    }
    public void testUsablePlaybackResultStillCompletes() throws Exception {
        String id = begin("playback");
        assertTrue(BridgeInteractionRegistry.invocationReturned(id, true).getBoolean("terminal"));
    }
}
