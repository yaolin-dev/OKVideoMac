package com.okvideomac.dexbridge;
import org.junit.Test;
import static org.junit.Assert.*;
import java.util.Set;
public class ConfigurationProxyOriginTest {
    @Test public void noGuestAddressDoesNotProduceAnInvalidCookieOrigin() {
        for(String ip:new String[]{null,"","  "}) assertEquals(Set.of("http://127.0.0.1:9979","http://localhost:9979"),BridgeConfigurationProxy.capabilityOrigins(ip,9979));
    }
    @Test public void realGuestAddressRetainsSameExistingOrigins() {
        assertEquals(Set.of("http://192.0.2.8:9979","http://127.0.0.1:9979","http://localhost:9979"),BridgeConfigurationProxy.capabilityOrigins("192.0.2.8",9979));
        assertEquals(2,BridgeConfigurationProxy.capabilityOrigins("127.0.0.1",9979).size());
        assertTrue(BridgeConfigurationProxy.capabilityOrigins("2001:db8::1",9979).contains("http://[2001:db8::1]:9979"));
    }
}
