package com.okvideomac.dexbridge;

import android.app.Application;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.VersionedPackage;
import android.os.Build;
import androidx.test.platform.app.InstrumentationRegistry;
import junit.framework.TestCase;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.util.UUID;

/** Verify the metadata boundary without a provider, account, second engine or permission grant. */
public final class PluginHostApplicationTest extends TestCase {
    private Application host() { return (Application) InstrumentationRegistry.getInstrumentation().getTargetContext().getApplicationContext(); }

    public void testMetadataQueriesAgreeAndDoNotMutateRealPackage() throws Exception {
        Application real = host();
        PluginHostApplication plugin = new PluginHostApplication(real);
        PackageManager pm = plugin.getPackageManager();
        assertEquals(PluginHostApplication.PACKAGE_NAME, plugin.getPackageName());
        assertSame(plugin, plugin.getApplicationContext());
        assertTrue(BridgeApplication.pluginContext(real) instanceof Application);
        for (String name : new String[]{plugin.getPackageName(), real.getPackageName()}) {
            PackageInfo info = pm.getPackageInfo(name, PackageManager.GET_SIGNATURES);
            assertEquals(PluginHostApplication.PACKAGE_NAME, info.packageName);
            assertEquals(589, info.versionCode);
            assertEquals("5.8.9", info.versionName);
            assertEquals(plugin.getApplicationInfo().nonLocalizedLabel, pm.getApplicationLabel(info.applicationInfo));
            PackageInfo actual = real.getPackageManager().getPackageInfo(real.getPackageName(), PackageManager.GET_SIGNATURES);
            assertEquals(actual.applicationInfo.uid, info.applicationInfo.uid);
            assertEquals(actual.applicationInfo.sourceDir, info.applicationInfo.sourceDir);
            assertEquals(actual.applicationInfo.dataDir, info.applicationInfo.dataDir);
            assertEquals(actual.signatures[0], info.signatures[0]);
            assertEquals(real.getPackageName(), actual.packageName);
            assertEquals(BuildConfig.VERSION_NAME, actual.versionName);
            info.applicationInfo.packageName = "mutated-fixture";
            assertEquals(plugin.getPackageName(), pm.getApplicationInfo(name, 0).packageName);
            if (Build.VERSION.SDK_INT >= 33) {
                assertEquals("5.8.9", pm.getPackageInfo(name, PackageManager.PackageInfoFlags.of(0)).versionName);
                assertEquals(589L, pm.getPackageInfo(new VersionedPackage(name, 589), PackageManager.PackageInfoFlags.of(0)).getLongVersionCode());
                assertEquals(plugin.getPackageName(), pm.getApplicationInfo(name, PackageManager.ApplicationInfoFlags.of(0)).packageName);
            }
        }
        android.content.ComponentName component = new android.content.ComponentName(real, BridgeActivity.class);
        assertEquals(real.getPackageName(), pm.getActivityInfo(component, 0).packageName);
        if (Build.VERSION.SDK_INT >= 33) {
            assertEquals(real.getPackageName(), pm.getActivityInfo(component, PackageManager.ComponentInfoFlags.of(0)).packageName);
            assertEquals(real.getApplicationInfo().uid, pm.getPackageUid(plugin.getPackageName(), PackageManager.PackageInfoFlags.of(0)));
        }
        assertNotNull(pm.getPackageArchiveInfo(real.getApplicationInfo().sourceDir, 0));
        PackageInfo system = pm.getPackageInfo("android", 0);
        assertEquals("android", system.packageName);
        assertEquals(real.getPackageManager().getPackageInfo("android", 0).versionName, system.versionName);
        assertEquals(real.getApplicationInfo().packageName, real.getPackageName());
    }

    public void testToastFromPluginContextUsesRealWindowIdentity() throws Exception {
        if (Build.VERSION.SDK_INT < 30) return;
        PluginHostApplication plugin = new PluginHostApplication(host());
        android.content.Intent intent = new android.content.Intent(host(), BridgeActivity.class).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK);
        android.app.Activity activity = InstrumentationRegistry.getInstrumentation().startActivitySync(intent);
        InstrumentationRegistry.getInstrumentation().waitForIdleSync();
        java.util.concurrent.CountDownLatch shown = new java.util.concurrent.CountDownLatch(1);
        java.util.concurrent.atomic.AtomicReference<android.widget.Toast> toast = new java.util.concurrent.atomic.AtomicReference<>();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            android.widget.Toast value = android.widget.Toast.makeText(plugin, "Host metadata fixture", android.widget.Toast.LENGTH_SHORT);
            value.addCallback(new android.widget.Toast.Callback() { @Override public void onToastShown() { shown.countDown(); } });
            toast.set(value); value.show();
        });
        try { assertTrue("A real Toast must show without a package/UID mismatch", shown.await(8, java.util.concurrent.TimeUnit.SECONDS)); }
        finally { InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { toast.get().cancel(); activity.finish(); }); }
    }

    public void testDeclaredCapabilitiesStayWithinApprovedScope() throws Exception {
        Application real = host();
        PackageInfo info = real.getPackageManager().getPackageInfo(real.getPackageName(), PackageManager.GET_PERMISSIONS);
        java.util.List<String> permissions = java.util.Arrays.asList(info.requestedPermissions);
        assertTrue(permissions.contains("android.permission.ACCESS_NETWORK_STATE"));
        assertTrue(permissions.contains("android.permission.READ_EXTERNAL_STORAGE"));
        assertTrue(permissions.contains("android.permission.WRITE_EXTERNAL_STORAGE"));
        for (String forbidden : new String[]{"android.permission.MANAGE_EXTERNAL_STORAGE", "android.permission.ACCESS_FINE_LOCATION", "android.permission.ACCESS_COARSE_LOCATION", "android.permission.NEARBY_WIFI_DEVICES", "android.permission.CHANGE_WIFI_STATE"}) {
            assertFalse(permissions.contains(forbidden));
        }
        android.net.ConnectivityManager network = (android.net.ConnectivityManager) real.getSystemService(Context.CONNECTIVITY_SERVICE);
        network.getActiveNetworkInfo(); // A real Binder query must not throw SecurityException.
    }

    public void testPluginCanReadWifiConnectionWithRealHostIdentity() throws Exception {
        Application real = host();
        PluginHostApplication plugin = new PluginHostApplication(real);
        String permission = "android.permission.ACCESS_WIFI_STATE";
        assertEquals(PackageManager.PERMISSION_GRANTED, real.checkCallingOrSelfPermission(permission));
        assertEquals(PackageManager.PERMISSION_GRANTED, plugin.getPackageManager().checkPermission(permission, plugin.getPackageName()));
        android.net.wifi.WifiManager wifi = (android.net.wifi.WifiManager) plugin.getSystemService(Context.WIFI_SERVICE);
        assertSame(real.getSystemService(Context.WIFI_SERVICE), wifi);
        // Match the provider's Binder call, without requesting scans, location or network changes.
        // Android may return redacted connection fields; the host must not synthesize them.
        wifi.getConnectionInfo();
    }

    public void testFilesPermissionsAndSystemServicesStayWithOriginalHost() throws Exception {
        Application real = host(); PluginHostApplication plugin = new PluginHostApplication(real);
        assertEquals(real.getFilesDir(), plugin.getFilesDir());
        assertEquals(real.getCacheDir(), plugin.getCacheDir());
        assertEquals(real.getCodeCacheDir(), plugin.getCodeCacheDir());
        assertEquals(real.getOpPackageName(), plugin.getOpPackageName());
        assertSame(real.getSystemService(Context.CONNECTIVITY_SERVICE), plugin.getSystemService(Context.CONNECTIVITY_SERVICE));
        assertSame(real.getContentResolver(), plugin.getContentResolver());
        assertSame(real.getSystemService(Context.WINDOW_SERVICE), plugin.getSystemService(Context.WINDOW_SERVICE));
        assertEquals(PluginHostApplication.PACKAGE_NAME, Context.class.getMethod("getPackageName").invoke(plugin));
        for (String permission : new String[]{"android.permission.INTERNET", "android.permission.MANAGE_EXTERNAL_STORAGE", "android.permission.ACCESS_NETWORK_STATE"}) {
            assertEquals(real.checkCallingOrSelfPermission(permission), plugin.checkCallingOrSelfPermission(permission));
            assertEquals(real.getPackageManager().checkPermission(permission, real.getPackageName()), plugin.getPackageManager().checkPermission(permission, plugin.getPackageName()));
        }
        String name = "metadata-fixture-" + UUID.randomUUID();
        File path = new File(real.getFilesDir(), name);
        try {
            try (FileOutputStream out = plugin.openFileOutput(name, Context.MODE_PRIVATE)) { out.write(42); }
            try (FileInputStream in = real.openFileInput(name)) { assertEquals(42, in.read()); }
            assertEquals(real.getPackageManager().getPackageUid(real.getPackageName(), 0), plugin.getPackageManager().getPackageUid(plugin.getPackageName(), 0));
        } finally { assertTrue(!path.exists() || path.delete()); }
    }
}
