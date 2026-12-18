package com.okvideomac.dexbridge;

import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Environment;
import androidx.test.platform.app.InstrumentationRegistry;
import static org.junit.Assert.*;
import org.junit.Test;
import org.junit.Assume;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;

/** Uses only a named, synthetic file created by the test driver in an isolated Android user. */
public final class LegacySharedStorageTest {
    @Test
    public void testLegacySharedReadWriteWithoutAllFilesAccess() throws Exception {
        Context host = InstrumentationRegistry.getInstrumentation().getTargetContext();
        String key = InstrumentationRegistry.getArguments().getString("fixtureKey", "");
        Assume.assumeTrue("Requires an explicitly provisioned isolated storage fixture", key.matches("[a-f0-9-]{36}"));
        boolean expected = InstrumentationRegistry.getArguments().getString("expectGranted", "false").equals("true");
        assertFalse(Environment.isExternalStorageManager());
        String[] permissions = host.getPackageManager().getPackageInfo(host.getPackageName(), PackageManager.GET_PERMISSIONS).requestedPermissions;
        assertFalse(java.util.Arrays.asList(permissions).contains("android.permission.MANAGE_EXTERNAL_STORAGE"));
        File file = new File(new File(Environment.getExternalStorageDirectory(), "OKVideoStorageFixture-" + key), "synthetic-account.txt");
        String stage = InstrumentationRegistry.getArguments().getString("stage", "verify");
        if (stage.equals("prepare")) {
            assertTrue(file.getParentFile().mkdirs());
            try (FileOutputStream output = new FileOutputStream(file)) { output.write(("synthetic-" + key).getBytes(StandardCharsets.UTF_8)); }
            return;
        }
        if (stage.equals("cleanup")) {
            assertTrue(!file.exists() || file.delete());
            assertTrue(!file.getParentFile().exists() || file.getParentFile().delete());
            return;
        }
        if (!expected) {
            try (FileInputStream input = new FileInputStream(file)) {
                fail("Shared ordinary files must remain denied before permission grant");
            } catch (java.io.IOException | SecurityException denied) { }
            return;
        }
        assertEquals(PackageManager.PERMISSION_GRANTED, host.checkSelfPermission("android.permission.READ_EXTERNAL_STORAGE"));
        assertEquals(PackageManager.PERMISSION_GRANTED, host.checkSelfPermission("android.permission.WRITE_EXTERNAL_STORAGE"));
        byte[] expectedBytes = ("synthetic-" + key).getBytes(StandardCharsets.UTF_8);
        try (FileInputStream input = new FileInputStream(file)) {
            byte[] actual = new byte[expectedBytes.length];
            assertEquals(expectedBytes.length, input.read(actual));
            assertTrue(java.util.Arrays.equals(expectedBytes, actual));
        }
        try (FileOutputStream output = new FileOutputStream(file)) { output.write(expectedBytes); }
        // Read back after closing the writer; a later instrumentation invocation repeats this.
        try (FileInputStream input = new FileInputStream(file)) { assertEquals('s', input.read()); }
    }
}
