package com.github.catvod.utils;

import org.junit.Test;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;
import static org.junit.Assert.*;

public class CatVodRuntimeUtilitiesTest {
    @Test public void atomicWritesPreservePreviousDataAndCloseFailedInputs() throws Exception {
        File root=Files.createTempDirectory("catvod-atomic").toFile();
        try {
            File target=new File(root,"nested/value");
            Path.writeAtomically(target,new byte[]{1,2,3});
            final boolean[] closed={false};
            InputStream failed=new InputStream() {
                public int read() throws IOException { throw new IOException("fixture read failure"); }
                public void close() { closed[0]=true; }
            };
            try { Path.writeAtomically(target,failed); fail("Expected read failure"); }
            catch(IOException expected) { assertEquals("fixture read failure",expected.getMessage()); }
            assertTrue(closed[0]);
            assertArrayEquals(new byte[]{1,2,3},Files.readAllBytes(target.toPath()));
            assertEquals(1,target.getParentFile().listFiles().length);
            Path.writeAtomically(target,target);
            assertEquals(3,Path.size(root));
            assertTrue(Path.available(new File(root,"missing/deeper"))>0);
            assertSame(target,Path.chmod(target));
            assertArrayEquals(new byte[]{4},Path.readToByte(new ByteArrayInputStream(new byte[]{4})));
        } finally { remove(root); }
    }

    @Test public void atomicWriteCancellationAndMoveFailureDoNotDeleteSource() throws Exception {
        File root=Files.createTempDirectory("catvod-cancel-write").toFile();
        try {
            File source=new File(root,"source");Path.writeAtomically(source,new byte[]{1});
            Thread.currentThread().interrupt();
            try { Path.writeAtomically(source,new byte[]{2}); fail("Expected cancellation"); }
            catch(InterruptedIOException expected) { }
            finally { Thread.interrupted(); }
            assertArrayEquals(new byte[]{1},Files.readAllBytes(source.toPath()));
            File destination=new File(root,"nonempty");assertTrue(destination.mkdir());
            Files.write(new File(destination,"keep").toPath(),new byte[]{3});
            try { Path.move(source,destination); fail("Expected failed rename"); }
            catch(IOException expected) { }
            assertArrayEquals(new byte[]{1},Files.readAllBytes(source.toPath()));
            assertArrayEquals(new byte[]{3},Files.readAllBytes(new File(destination,"keep").toPath()));
        } finally { remove(root); }
    }

    @Test public void languageConversionAndActionLinksKeepTheirUpstreamContract() {
        assertEquals("萬與",Trans.convert("万与","ZH-Hant"));
        assertEquals("万与",Trans.convert("萬與","zh-CN"));
        assertEquals("萬與",Trans.convert("萬與","en"));
        assertNull(Trans.convert(null,"zh-CN"));
        com.google.gson.JsonObject target=new com.google.gson.JsonObject();target.addProperty("url","https://example.invalid/?a=1&b=<value>");
        assertEquals("[a=cr:{\"url\":\"https://example.invalid/?a=1&b=<value>\"}/]中文[/a]",Json.link("中文",target));
        try { Json.link("x",null);fail("Missing target must fail"); }
        catch(IllegalArgumentException expected) { }
    }

    @Test public void cryptoMatchesIndependentAesAndDigestVectors() throws Exception {
        assertEquals("900150983cd24fb0d6963f7d28e17f72", Crypto.md5("abc"));
        assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Crypto.sha256("abc"));
        // NIST GCM vector: zero AES-128 key, 96-bit zero IV, empty plaintext.
        assertEquals("58e2fccefa7e3061367f1d57a4e7455a", Crypto.aes("AES/GCM/NoPadding", true, "", false,
                "00000000000000000000000000000000", "000000000000000000000000", false));
        File file = Files.createTempFile("catvod-digest", ".txt").toFile();
        try {
            Files.write(file.toPath(), "abc".getBytes(StandardCharsets.UTF_8));
            assertTrue(Crypto.equals(file, "900150983CD24FB0D6963F7D28E17F72"));
            assertFalse(Crypto.equals(file, "bad"));
        } finally { file.delete(); }
    }

    @Test public void gzipRoundTripAndFailedReplacementDoNotReportSuccess() throws Exception {
        File root = Files.createTempDirectory("catvod-gzip").toFile();
        try {
            byte[] content = "中文配置\nUnicode 😀".getBytes(StandardCharsets.UTF_8);
            File gzip = new File(root, "nested/content.gz"), plain = new File(root, "out/data.txt");
            assertTrue(Archive.gzipCompress(content, gzip));
            assertTrue(Archive.gzipDecompress(gzip, plain));
            assertArrayEquals(content, Files.readAllBytes(plain.toPath()));
            File directoryTarget = new File(root, "directory");
            assertTrue(directoryTarget.mkdir());
            Files.write(new File(directoryTarget, "keep").toPath(), content);
            assertFalse(Archive.gzipCompress(content, directoryTarget));
            assertArrayEquals(content, Files.readAllBytes(new File(directoryTarget, "keep").toPath()));
        } finally { remove(root); }
    }

    @Test public void zipRejectsEscapeAndEnforcesExpandedSize() throws Exception {
        File root = Files.createTempDirectory("catvod-zip").toFile();
        try {
            File zip = new File(root, "input.zip");
            try (ZipOutputStream out = new ZipOutputStream(new FileOutputStream(zip))) {
                out.putNextEntry(new ZipEntry("../escape.txt")); out.write(new byte[]{1}); out.closeEntry();
                out.putNextEntry(new ZipEntry("sub/valid.txt")); out.write(new byte[]{2,3,4}); out.closeEntry();
            }
            File destination = new File(root, "new/destination");
            assertTrue(Archive.zipDecompress(zip, destination, 2, 4));
            assertFalse(new File(root, "new/escape.txt").exists());
            assertArrayEquals(new byte[]{2,3,4}, Files.readAllBytes(new File(destination, "sub/valid.txt").toPath()));
            assertFalse(Archive.zipDecompress(zip, new File(root, "limited"), 2, 2));
        } finally { remove(root); }
    }

    @Test public void runtimeAssetReadsPropagateIoFailure() throws Exception {
        InputStream broken = new InputStream() {
            @Override public int read() throws IOException { throw new IOException("fixture"); }
        };
        try { Path.readOrThrow(broken); fail("must preserve read error"); }
        catch (IOException expected) { assertEquals("fixture", expected.getMessage()); }
    }

    private static void remove(File file) throws IOException {
        if (file.isDirectory()) for (File child : file.listFiles()) remove(child);
        Files.deleteIfExists(file.toPath());
    }
}
