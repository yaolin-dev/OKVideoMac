package com.okvideomac.dexbridge;

import java.io.IOException;
import org.junit.Test;
import static org.junit.Assert.*;

public class ProviderReflectionTest {
    static Throwable failure;
    public static void initializer() throws Throwable { if (failure != null) throw failure; }
    @Test public void preservesOriginalExceptionErrorAndSuccessfulReturn() throws Exception {
        for (Throwable expected : new Throwable[]{new IOException("network"),
                new ClassNotFoundException("dependency"), new NoSuchMethodError("API")}) {
            failure = expected;
            try { ProviderReflection.invoke(getClass().getMethod("initializer"), null); fail(); }
            catch (Throwable actual) { assertSame(expected, actual); }
        }
        failure = null;
        assertNull(ProviderReflection.invoke(getClass().getMethod("initializer"), null));
    }
}
