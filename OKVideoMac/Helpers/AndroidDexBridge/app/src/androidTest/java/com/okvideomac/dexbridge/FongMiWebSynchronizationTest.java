package com.okvideomac.dexbridge;

import android.webkit.WebView;
import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

public final class FongMiWebSynchronizationTest extends TestCase {
    private static final String URL = "https://one.fixture.invalid/private/login";
    private BridgeSiteCookies store;
    private BridgeWebProfile profile;
    private WebView web;
    private final AtomicBoolean owns = new AtomicBoolean(true);
    private final AtomicReference<String> failure = new AtomicReference<>();

    @Override protected void setUp() throws Exception {
        store = new BridgeSiteCookies(InstrumentationRegistry.getInstrumentation().getTargetContext(), UUID.randomUUID().toString());
        assertTrue(store.setCookie(URL, "session=native; Path=/private; HttpOnly; Secure; SameSite=Lax; Max-Age=600"));
        CountDownLatch ready = new CountDownLatch(1);
        ui(() -> {
            web = new WebView(InstrumentationRegistry.getInstrumentation().getTargetContext());
            profile = new BridgeWebProfile(web, store, BridgeProviderWebRequest.forURL(URL), owns::get, () -> {}, failure::set);
            profile.start(ready::countDown);
        });
        assertTrue("Profile import did not complete: " + failure.get(), ready.await(5, TimeUnit.SECONDS));
        assertNull(failure.get());
    }

    @Override protected void tearDown() {
        ui(() -> { if (profile != null) { profile.close(); profile.manager.removeAllCookies(null); } if (web != null) web.destroy(); });
    }

    public void testRealBidirectionalCookiesKeepScopeAndAttributes() throws Exception {
        assertEquals("session=native", profile.manager.getCookie(URL));
        write("web=browser; Path=/private; HttpOnly; Secure; SameSite=Strict; Max-Age=600");
        ui(() -> assertTrue(profile.syncNow()));
        assertTrue(store.getCookie(URL).contains("web=browser"));
        assertEquals("", store.getCookie("http://one.fixture.invalid/private/login"));
        assertEquals("", store.getCookie("https://sub.one.fixture.invalid/private/login"));
        assertEquals("", store.getCookie("https://one.fixture.invalid/other"));
        assertTrue(store.setCookie(URL, "session=new-native; Path=/private; HttpOnly; Secure; SameSite=Lax; Max-Age=600"));
        waitCookie("session=new-native", true);
        assertTrue(profile.manager.getCookie(URL).contains("web=browser"));
    }

    public void testNativeDeletionCannotResurrectAndPreservesUnobservedBrowserWrite() throws Exception {
        write("web=unsynced; Path=/private; Secure");
        assertTrue(store.setCookie(URL, "session=; Path=/private; Max-Age=0"));
        waitCookie("session=native", false);
        assertTrue(profile.manager.getCookie(URL).contains("web=unsynced"));
        ui(() -> assertTrue(profile.syncNow()));
        assertEquals("web=unsynced", store.getCookie(URL));
    }

    public void testExpiredOwnerCannotImportOrPublishCookies() throws Exception {
        write("session=stale-web; Path=/private; Secure");
        owns.set(false);
        ui(() -> { assertFalse(profile.syncNow()); profile.close(); });
        assertEquals("session=native", store.getCookie(URL));
    }

    public void testCapabilityCookiesStayOutOfNativeProviderJar() throws Exception {
        write("OKVideoConfigSession=internal-only; Path=/private; HttpOnly; Secure");
        ui(() -> assertTrue(profile.syncNow()));
        assertEquals("session=native", store.getCookie(URL));
        assertFalse(store.setCookie(URL, "OKVideoConfigSession=forged; Path=/"));
    }

    public void testDismissalSavesFinalCookiesWithoutWaitingForTimer() throws Exception {
        write("session=final-web; Path=/private; Secure");
        ui(profile::close);
        assertEquals("session=final-web", store.getCookie(URL));
    }

    private void write(String cookie) throws Exception {
        CountDownLatch done = new CountDownLatch(1);
        ui(() -> profile.manager.setCookie(URL, cookie, ok -> { assertTrue(ok); done.countDown(); }));
        assertTrue(done.await(5, TimeUnit.SECONDS));
    }

    private void waitCookie(String value, boolean present) throws Exception {
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (System.nanoTime() < end) {
            assertNull(failure.get());
            String cookies = profile.manager.getCookie(URL);
            if ((cookies != null && cookies.contains(value)) == present) return;
            Thread.sleep(20);
        }
        fail("Cookie propagation timed out");
    }

    private static void ui(Runnable work) { InstrumentationRegistry.getInstrumentation().runOnMainSync(work); }
}
