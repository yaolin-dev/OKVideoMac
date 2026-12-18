package com.okvideomac.dexbridge;

import org.junit.Test;
import static org.junit.Assert.*;

public final class SpiderClassResolverTest {
    @Test public void missingClassIsFailureInsteadOfEmptyProvider() throws Exception {
        try {
            SpiderClassResolver.instantiate(getClass().getClassLoader(), "csp_AbsentFixture");
            fail("Missing provider must be reported");
        } catch (IllegalStateException error) {
            assertEquals("SPIDER_CLASS_MISSING: csp_AbsentFixture", error.getMessage());
            assertTrue(error.getCause() instanceof ClassNotFoundException);
        }
    }

    @Test public void invalidAPIIsNotReinterpretedAsClass() throws Exception {
        for (String api : new String[]{"csp_", "./provider.py", "https://example.invalid/script.js"}) {
            try { SpiderClassResolver.instantiate(getClass().getClassLoader(), api); fail(api); }
            catch (IllegalArgumentException expected) { }
        }
    }

    @Test public void presentClassIsCreatedNormally() throws Exception {
        Object value = SpiderClassResolver.instantiate(getClass().getClassLoader(), "csp_CompatibilityFixture");
        assertEquals("com.github.catvod.spider.CompatibilityFixture", value.getClass().getName());
    }
}
