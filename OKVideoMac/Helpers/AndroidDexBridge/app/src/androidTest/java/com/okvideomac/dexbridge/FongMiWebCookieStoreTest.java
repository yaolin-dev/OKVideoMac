package com.okvideomac.dexbridge;

import android.content.Context;
import android.content.ContextWrapper;
import android.content.SharedPreferences;
import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Proxy;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TimeZone;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

public final class FongMiWebCookieStoreTest extends TestCase {
    private static final String URL = "https://one.fixture.invalid/private/login";
    private Context context() { return InstrumentationRegistry.getInstrumentation().getTargetContext(); }
    private BridgeSiteCookies store() { return new BridgeSiteCookies(context(), UUID.randomUUID().toString()); }

    public void testCanonicalWebAttributesAndAbsoluteExpirySurvivePersistence() throws Exception {
        String scope = UUID.randomUUID().toString();
        BridgeSiteCookies store = new BridgeSiteCookies(context(), scope);
        long expiry = (System.currentTimeMillis() / 1000 + 60) * 1000;
        List<String> info = List.of("host=alpha; domain=one.fixture.invalid; path=/private; secure; httponly; samesite=lax; expires=" + date(expiry),
                "domain=shared; domain=.fixture.invalid; path=/; samesite=strict");
        assertEquals(BridgeSiteCookies.SyncResult.SYNCED, store.syncFromWeb(Map.of(URL, info), store.snapshot()));
        assertEquals("host=alpha; domain=shared", store.getCookie(URL));
        assertEquals("domain=shared", store.getCookie("http://one.fixture.invalid/private/login"));
        assertEquals("domain=shared", store.getCookie("https://two.fixture.invalid/private/login"));
        var before = store.snapshot();
        assertEquals(BridgeSiteCookies.SyncResult.SYNCED, store.syncFromWeb(Map.of(URL, info), before));
        assertEquals(before.revision, store.snapshot().revision);
        BridgeSiteCookies reopened = new BridgeSiteCookies(context(), scope);
        assertEquals("host=alpha", reopened.getCookie(URL));
        var cookie = reopened.snapshot().cookies.get(0);
        assertTrue(cookie.hostOnly()); assertTrue(cookie.secure()); assertTrue(cookie.httpOnly());
        assertEquals("lax", cookie.sameSite().toLowerCase(Locale.ROOT));
        assertEquals(expiry, cookie.expiresAt());
        assertEquals("", reopened.getCookie("https://sub.one.fixture.invalid/private/login"));
        assertEquals("", reopened.getCookie("https://one.fixture.invalid/other"));
    }

    public void testBrowserDeletionPreservesOtherPathsAndDomains() {
        BridgeSiteCookies store = store();
        assertTrue(store.setCookie(URL, "visible=old; Path=/"));
        assertTrue(store.setCookie(URL, "elsewhere=keep; Path=/other"));
        assertTrue(store.setCookie("https://another.invalid/", "other=keep; Path=/"));
        assertEquals(BridgeSiteCookies.SyncResult.SYNCED, store.syncFromWeb(Map.of(URL, List.of()), store.snapshot()));
        assertEquals("", store.getCookie(URL));
        assertEquals("elsewhere=keep", store.getCookie("https://one.fixture.invalid/other"));
        assertEquals("other=keep", store.getCookie("https://another.invalid/"));
    }

    public void testConcurrentNativeDeletionAndForeignSnapshotsCannotBeOverwritten() {
        BridgeSiteCookies store = store();
        assertTrue(store.setCookie(URL, "session=old; Path=/"));
        var old = store.snapshot();
        assertTrue(store.setCookie(URL, "session=; Path=/; Max-Age=0"));
        assertEquals(BridgeSiteCookies.SyncResult.STALE, store.syncFromWeb(Map.of(URL,
                List.of("session=old; domain=one.fixture.invalid; path=/")), old));
        assertEquals("", store.getCookie(URL));
        assertEquals(BridgeSiteCookies.SyncResult.INVALID, store.syncFromWeb(Map.of(URL, List.of()), store().snapshot()));
    }

    public void testInvalidImportIsAtomicAndPartitionedCookiesAreNotFlattened() {
        BridgeSiteCookies store = store();
        assertTrue(store.setCookie(URL, "session=old; Path=/"));
        assertEquals(BridgeSiteCookies.SyncResult.INVALID, store.syncFromWeb(Map.of(URL,
                List.of("valid=new; domain=one.fixture.invalid; path=/", "oversized=" + "x".repeat(4096))), store.snapshot()));
        assertEquals("session=old", store.getCookie(URL));
        Map<String, List<String>> tooMany = new java.util.LinkedHashMap<>();
        for (int i = 0; i < 129; i++) tooMany.put("https://one.fixture.invalid/" + i, List.of());
        assertEquals(BridgeSiteCookies.SyncResult.INVALID, store.syncFromWeb(tooMany, store.snapshot()));
        assertEquals("session=old", store.getCookie(URL));
        assertEquals(BridgeSiteCookies.SyncResult.SYNCED, store.syncFromWeb(Map.of(URL,
                List.of("session=partitioned; domain=one.fixture.invalid; path=/; secure; partitioned")), store.snapshot()));
        assertEquals("", store.getCookie(URL));
    }

    public void testNativeObserversDoNotEchoBrowserSyncOrDetachNewerObserver() {
        BridgeSiteCookies store = store();
        AtomicInteger oldEvents = new AtomicInteger(), newEvents = new AtomicInteger();
        var old = store.observe(snapshot -> oldEvents.incrementAndGet());
        var current = store.observe(snapshot -> newEvents.incrementAndGet());
        old.close();
        assertTrue(store.setCookie(URL, "session=native; Path=/"));
        assertEquals(0, oldEvents.get()); assertEquals(1, newEvents.get());
        assertEquals(BridgeSiteCookies.SyncResult.SYNCED, store.syncFromWeb(Map.of(URL,
                List.of("session=web; domain=one.fixture.invalid; path=/")), store.snapshot()));
        assertEquals(1, newEvents.get());
        assertTrue(store.setCookie(URL, "session=; Path=/; Max-Age=0"));
        assertEquals(2, newEvents.get());
        current.close();
        assertTrue(store.setCookie(URL, "session=after; Path=/"));
        assertEquals(2, newEvents.get());
    }

    public void testStorageFailureRollsBackNativeAndBrowserUpdates() throws Exception {
        AtomicBoolean fail = new AtomicBoolean();
        Context failing = new ContextWrapper(context()) {
            @Override public SharedPreferences getSharedPreferences(String name, int mode) {
                SharedPreferences original = super.getSharedPreferences(name, mode);
                return (SharedPreferences) Proxy.newProxyInstance(getClass().getClassLoader(), new Class<?>[]{SharedPreferences.class}, (proxy, method, args) -> {
                    try {
                        Object value = method.invoke(original, args);
                        if (!method.getName().equals("edit")) return value;
                        SharedPreferences.Editor editor = (SharedPreferences.Editor) value;
                        return Proxy.newProxyInstance(getClass().getClassLoader(), new Class<?>[]{SharedPreferences.Editor.class}, (editorProxy, edit, editArgs) -> {
                            if (edit.getName().equals("commit") && fail.get()) return false;
                            try { Object returned = edit.invoke(editor, editArgs); return returned == editor ? editorProxy : returned; }
                            catch (InvocationTargetException error) { throw error.getCause(); }
                        });
                    } catch (InvocationTargetException error) { throw error.getCause(); }
                });
            }
        };
        BridgeSiteCookies store = new BridgeSiteCookies(failing, UUID.randomUUID().toString());
        assertTrue(store.setCookie(URL, "session=before; Path=/; Max-Age=3600; SameSite=Strict"));
        var initial = store.snapshot();
        AtomicInteger events = new AtomicInteger();
        try (var observation = store.observe(snapshot -> events.incrementAndGet())) {
            fail.set(true);
            assertFalse(store.setCookie(URL, "session=after; Path=/; Max-Age=3600"));
            assertEquals("session=before", store.getCookie(URL));
            assertEquals(initial.revision, store.snapshot().revision);
            assertEquals(BridgeSiteCookies.SyncResult.STORAGE_FAILED, store.syncFromWeb(Map.of(URL,
                    List.of("session=web; domain=one.fixture.invalid; path=/; expires=" + date(System.currentTimeMillis() + 60000))), store.snapshot()));
            assertEquals("session=before", store.getCookie(URL));
            assertEquals(initial.revision, store.snapshot().revision);
            assertEquals(0, events.get());
        }
    }

    private static String date(long time) {
        SimpleDateFormat format = new SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss z", Locale.US);
        format.setTimeZone(TimeZone.getTimeZone("GMT"));
        return format.format(new Date(time));
    }
}
