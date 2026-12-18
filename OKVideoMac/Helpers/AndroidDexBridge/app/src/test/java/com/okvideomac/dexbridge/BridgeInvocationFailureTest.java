package com.okvideomac.dexbridge;

import java.net.SocketException;
import java.util.concurrent.CancellationException;
import org.junit.Test;
import static org.junit.Assert.*;

public class BridgeInvocationFailureTest {
    @Test public void retainsBoundedRootCauseForInitializationAndReflectionFailures() {
        String message = BridgeInvocationFailure.message(new IllegalStateException("DEX Init failed",
                new java.lang.reflect.InvocationTargetException(new NoSuchMethodError("required API"))));
        assertTrue(message.contains("DEX Init failed"));
        assertTrue(message.contains("NoSuchMethodError"));
        assertTrue(message.contains("required API"));
        assertTrue(BridgeInvocationFailure.message(new IllegalStateException("x".repeat(5000))).length() < 600);
    }
    @Test public void distinguishesExhaustedRecoveryNetworkEntryAndCancellation() {
        assertEquals("sourceUnavailable", BridgeInvocationFailure.kind(new ProviderDetailRecovery.Unavailable()));
        assertEquals("network", BridgeInvocationFailure.kind(new RuntimeException(new SocketException("reset"))));
        assertEquals("sourceEntry", BridgeInvocationFailure.kind(new IllegalArgumentException("Expected URL scheme")));
        assertEquals("cancelled", BridgeInvocationFailure.kind(new CancellationException()));
        assertEquals("cancelled", BridgeInvocationFailure.kind(new InterruptedException()));
        assertEquals("provider", BridgeInvocationFailure.kind(new IllegalStateException("empty list")));
    }
}
