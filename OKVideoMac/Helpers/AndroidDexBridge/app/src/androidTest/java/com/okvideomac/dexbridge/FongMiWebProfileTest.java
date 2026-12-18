package com.okvideomac.dexbridge;

import android.webkit.CookieManager;
import android.webkit.WebView;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.webkit.CookieManagerCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import junit.framework.TestCase;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Uses only two profiles belonging to this isolated fixture application. */
public final class FongMiWebProfileTest extends TestCase {
    public void testRealWebViewProfilesIsolateCookiesAndExposeCanonicalAttributes() throws Exception {
        var instrumentation = InstrumentationRegistry.getInstrumentation();
        WebView[] views = new WebView[2];
        CookieManager[] jars = new CookieManager[2];
        CountDownLatch cleared = new CountDownLatch(2);
        try {
            instrumentation.runOnMainSync(() -> {
                assertTrue("The dedicated test WebView must support isolated profiles", WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE));
                assertTrue("Cookie attributes are required for safe synchronization", WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO));
                for (int i = 0; i < 2; i++) {
                    views[i] = new WebView(instrumentation.getTargetContext());
                    WebViewCompat.setProfile(views[i], "okvideo-web-fixture-" + i);
                    jars[i] = WebViewCompat.getProfile(views[i]).getCookieManager();
                    jars[i].removeAllCookies(done -> cleared.countDown());
                }
            });
            assertTrue(cleared.await(5, TimeUnit.SECONDS));
            String url = "https://one.fixture.invalid/private/login";
            CountDownLatch written = new CountDownLatch(2);
            instrumentation.runOnMainSync(() -> {
                jars[0].setCookie(url, "host=alpha; Path=/private; Secure; HttpOnly; SameSite=Lax; Max-Age=60", ok -> { assertTrue(ok); written.countDown(); });
                jars[0].setCookie(url, "domain=shared; Domain=fixture.invalid; Path=/; SameSite=Strict", ok -> { assertTrue(ok); written.countDown(); });
            });
            assertTrue(written.await(5, TimeUnit.SECONDS));
            String first = jars[0].getCookie(url);
            assertTrue(first.contains("host=alpha"));
            assertTrue(first.contains("domain=shared"));
            assertNull(jars[1].getCookie(url));
            assertEquals("domain=shared", jars[0].getCookie("https://two.fixture.invalid/private/login"));
            List<String> info = CookieManagerCompat.getCookieInfo(jars[0], url);
            String host = info.stream().filter(value -> value.startsWith("host=")).findFirst().orElseThrow();
            String domain = info.stream().filter(value -> value.startsWith("domain=")).findFirst().orElseThrow();
            assertTrue(host, host.contains("domain=one.fixture.invalid"));
            assertFalse(host, host.contains("domain=.one.fixture.invalid"));
            assertTrue(host, host.toLowerCase().contains("expires="));
            assertFalse(host, host.toLowerCase().contains("max-age="));
            assertTrue(host, host.toLowerCase().contains("httponly"));
            assertTrue(host, host.toLowerCase().contains("samesite=lax"));
            assertTrue(domain, domain.contains("domain=.fixture.invalid"));
            BridgeSiteCookies stored = new BridgeSiteCookies(instrumentation.getTargetContext(), java.util.UUID.randomUUID().toString());
            assertEquals(BridgeSiteCookies.SyncResult.SYNCED, stored.syncFromWeb(java.util.Map.of(url, info), stored.snapshot()));
            assertTrue(stored.getCookie(url).contains("host=alpha"));
            assertEquals("domain=shared", stored.getCookie("https://two.fixture.invalid/private/login"));
            assertEquals("domain=shared", stored.getCookie("http://one.fixture.invalid/private/login"));
        } finally {
            instrumentation.runOnMainSync(() -> {
                for (int i = 0; i < 2; i++) {
                    if (jars[i] != null) jars[i].removeAllCookies(null);
                    if (views[i] != null) views[i].destroy();
                }
            });
        }
    }
}
