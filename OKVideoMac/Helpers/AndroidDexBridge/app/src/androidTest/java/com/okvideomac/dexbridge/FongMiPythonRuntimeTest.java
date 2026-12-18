package com.okvideomac.dexbridge;

import com.chaquo.python.PyObject;
import com.chaquo.python.Python;
import com.fongmi.chaquo.Loader;
import com.fongmi.chaquo.Spider;
import com.github.catvod.runtime.PythonRuntime;
import com.github.catvod.utils.RuntimeModule;
import junit.framework.TestCase;
import org.json.JSONObject;
import java.io.InputStream;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** Real CPython/JNI and extension loading on the explicitly owned test AVD. */
public final class FongMiPythonRuntimeTest extends TestCase {
    public void testGeneratedKeysRoundTripAcrossCryptoProviders() throws Exception {
        RuntimeModule.PYTHON.entry(PythonRuntime.class).check();
        String source = """
                from Crypto.PublicKey import RSA
                from cryptography.hazmat.primitives.asymmetric import rsa, ed25519
                from cryptography.hazmat.primitives import serialization as s
                generated = RSA.generate(2048)
                pem = generated.export_key(format='PEM', pkcs=8)
                loaded = s.load_pem_private_key(pem, password=None)
                assert loaded.private_numbers().p * loaded.private_numbers().q == generated.n
                for key in (loaded, ed25519.Ed25519PrivateKey.generate()):
                    encoded = key.private_bytes(s.Encoding.PEM, s.PrivateFormat.OpenSSH, s.NoEncryption())
                    decoded = s.load_ssh_private_key(encoded, password=None)
                    assert key.public_key().public_bytes(s.Encoding.OpenSSH, s.PublicFormat.OpenSSH) == decoded.public_key().public_bytes(s.Encoding.OpenSSH, s.PublicFormat.OpenSSH)
                    encrypted = key.private_bytes(s.Encoding.PEM, s.PrivateFormat.PKCS8, s.BestAvailableEncryption(b'fixture-passphrase'))
                    decrypted = s.load_pem_private_key(encrypted, password=b'fixture-passphrase')
                    assert key.public_key().public_bytes(s.Encoding.OpenSSH, s.PublicFormat.OpenSSH) == decrypted.public_key().public_bytes(s.Encoding.OpenSSH, s.PublicFormat.OpenSSH)
                returned = loaded.private_bytes(s.Encoding.PEM, s.PrivateFormat.PKCS8, s.NoEncryption())
                assert RSA.import_key(returned).n == generated.n
                """;
        try (PyObject globals = Python.getInstance().getBuiltins().callAttr("dict")) {
            Python.getInstance().getBuiltins().callAttr("exec", source, globals);
        }
    }

    public void testBundledInterpreterAndNativeExtensions() throws Exception {
        assertFalse(RuntimeModule.PYTHON.isExternal());
        RuntimeModule.PYTHON.entry(PythonRuntime.class).check();
        String source = """
                import sys, json, ssl, sqlite3, ctypes, lzma, ujson, numpy, pywasm
                from lxml import etree
                from Crypto.Cipher import AES
                from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
                data = bytes(range(16))
                key = bytes(reversed(range(16)))
                first = AES.new(key, AES.MODE_ECB).encrypt(data)
                engine = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
                second = engine.update(data) + engine.finalize()
                assert first == second
                assert lzma.decompress(lzma.compress(data)) == data
                assert etree.fromstring('<value>中文</value>'.encode()).text == '中文'
                assert numpy.linalg.det(numpy.array([[1., 2.], [3., 5.]])) < 0
                assert ujson.loads(ujson.dumps({'value': '😀'}))['value'] == '😀'
                result = json.dumps({'python': sys.version.split()[0], 'ssl': ssl.OPENSSL_VERSION,
                    'ujson': ujson.__version__, 'numpy': numpy.__version__})
                """;
        try (PyObject globals = Python.getInstance().getBuiltins().callAttr("dict")) {
            Python.getInstance().getBuiltins().callAttr("exec", source, globals);
            // PyObject.get accesses attributes; this value is a Python dict.
            JSONObject result = new JSONObject(globals.callAttr("__getitem__", "result").toString());
            assertEquals("3.10.22", result.getString("python"));
            assertTrue(result.getString("ssl").startsWith("OpenSSL 3.5.9"));
            assertEquals("5.11.0", result.getString("ujson"));
            assertEquals("1.26.2", result.getString("numpy"));
        }
    }

    public void testPythonSpiderMethodsLocalAndJavaScriptBridge() throws Exception {
        String source = """
                from base.spider import Spider as Base
                class Spider(Base):
                    def init(self, extend=''):
                        self.extend = extend
                    def homeContent(self, filter):
                        return {'class': [{'type_id':'1', 'type_name':self.extend}]}
                    def detailContent(self, ids):
                        return {'list':[{'vod_id':ids[0], 'vod_name':self.siteKey}]}
                    def playerContent(self, flag, id, vipFlags):
                        return {'url':'https://fixture.invalid/media.m3u8', 'flag':flag, 'flags':vipFlags}
                    def action(self, action):
                        if action:
                            self.local.set('value', action)
                        return {'value': self.local.get('value'), 'answer': self.js.eval('n*7', {'globals': {'n': 6}})}
                """;
        String scope = UUID.randomUUID().toString();
        Spider first = spider(source, scope + ":a");
        Spider second = spider(source, scope + ":b");
        try {
            assertEquals("fixture", new JSONObject(first.homeContent(true)).getJSONArray("class").getJSONObject(0).getString("type_name"));
            assertEquals(scope + ":a", new JSONObject(first.detailContent(List.of("one"))).getJSONArray("list").getJSONObject(0).getString("vod_name"));
            JSONObject play = new JSONObject(first.playerContent("qq", "episode", List.of("qq", "youku")));
            assertEquals(2, play.getJSONArray("flags").length());
            assertEquals("value", new JSONObject(first.action("value")).getString("value"));
            JSONObject other = new JSONObject(second.action(""));
            assertTrue(other.isNull("value"));
            assertEquals(42, other.getInt("answer"));
        } finally { first.close(); first.destroy(); second.close(); second.destroy(); }
    }

    public void testPythonProxyStreamsBeyondEightMiBAndClosesGenerator() throws Exception {
        String source = """
                from base.spider import Spider as Base
                class Spider(Base):
                    def init(self, extend=''):
                        self.stopped = False
                    def proxy(self, params):
                        def chunks():
                            try:
                                for index in range(145):
                                    yield bytes([index % 251]) * 65536
                            finally:
                                self.stopped = True
                        return [200, 'application/octet-stream', self.net.stream(chunks())['stream'], {'X-Fixture':'python'}]
                    def action(self, action):
                        return {'stopped':self.stopped}
                """;
        Spider spider = spider(source, UUID.randomUUID().toString());
        try {
            Object[] response = spider.proxy(Map.of());
            assertEquals(200, response[0]);
            long total = 0;
            try (InputStream stream = (InputStream) response[2]) {
                byte[] data = new byte[32768]; int count;
                while ((count = stream.read(data)) != -1) {
                    for (int i = 0; i < count; i++) assertEquals((int) (((total + i) / 65536) % 251), data[i] & 255);
                    total += count;
                }
            }
            assertEquals(145L * 65536, total);
            assertTrue(new JSONObject(spider.action("")).getBoolean("stopped"));
        } finally { spider.close(); spider.destroy(); }
    }

    private Spider spider(String source, String site) {
        Spider spider = new Loader().spider(source, site, null, () -> "OKVideo fixture");
        spider.init(com.github.catvod.Runtime.context(), "fixture");
        return spider;
    }
}
