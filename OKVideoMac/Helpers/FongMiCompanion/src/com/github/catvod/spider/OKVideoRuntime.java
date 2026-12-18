package com.github.catvod.spider;

import android.content.Context;
import android.net.Uri;
import com.github.catvod.crawler.Spider;
import com.github.catvod.net.Download;
import com.github.catvod.utils.Local;
import com.github.catvod.utils.Path;
import dalvik.system.DexClassLoader;
import java.io.*;
import java.lang.reflect.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.regex.*;
import java.util.zip.ZipFile;
import org.json.*;

/** Generic host adapter; loaded only inside the unmodified upstream app. */
public final class OKVideoRuntime extends Spider {
    private Spider delegate;
    private Method legacyProxy;
    private boolean hostOwned;
    private File jarFile;
    private int serverPort;
    private static final Pattern URLS = Pattern.compile("http://(?:127\\.0\\.0\\.1|localhost):[0-9]+/proxy(?:\\?[^\\s\"'<>]*)?");

    @Override public void init(Context context, String extend) throws Exception {
        JSONObject input = new JSONObject(extend);
        String api = input.getString("api");
        if (!api.startsWith("csp_")) throw new IllegalArgumentException("Java Spider required");
        serverPort = input.getInt("serverPort");
        if (serverPort < 1 || serverPort > 65535) throw new IllegalArgumentException("Invalid server port");
        String[] parts = input.getString("jar").split(";md5;", 2);
        Uri url = Uri.parse(parts[0]);
        if (!Arrays.asList("http", "https").contains(url.getScheme())) throw new IllegalArgumentException("HTTP JAR required");
        String expected = parts.length == 2 ? parts[1].trim().toLowerCase(Locale.ROOT) : "";
        if (!expected.isEmpty() && !expected.matches("[a-f0-9]{32}")) throw new IllegalArgumentException("Invalid JAR checksum");
        File cache = new File(context.getCacheDir(), "okvideo-runtime");
        if (!cache.isDirectory() && !cache.mkdirs()) throw new IOException("Cannot create adapter cache");
        // Transport tokens expire after loading. Only verified bytes enter the host JAR cache.
        jarFile = new File(cache, UUID.randomUUID().toString() + ".jar");
        try {
            Download.create(parts[0], jarFile).get();
            if (jarFile.length() == 0 || jarFile.length() > 64 * 1024 * 1024) throw new IOException("Invalid JAR size");
            if (!expected.isEmpty() && !expected.equals(digest(jarFile, "MD5"))) throw new IOException("JAR checksum mismatch");
            try (ZipFile zip = new ZipFile(jarFile)) {
                if (zip.getEntry("classes.dex") == null) throw new IOException("DEX entry missing");
            }
            if (!jarFile.setReadOnly()) throw new IOException("Cannot protect DEX file");
            String scope = input.getString("componentScope");
            String owner = input.getString("storageKey");
            if (!scope.matches("[a-f0-9]{64}") || !owner.matches("[a-f0-9]{64}"))
                throw new IllegalArgumentException("Invalid host scope");
            String name = api.substring(4);
            String prefix = "com.github.catvod.spider.";
            if (name.startsWith(prefix)) name = name.substring(prefix.length());
            if (!name.contains(".")) {
                // Use the same Site.spider() and JAR cache as the upstream VOD host.
                String artifact = "okvideo:" + scope + "/" + digest(jarFile, "SHA-256");
                String checksum = digest(jarFile, "MD5");
                File target = Path.jar(artifact);
                // Both files are on the private cache filesystem. A rename publishes a
                // complete read-only file even if another site loads the same JAR.
                if (!jarFile.renameTo(target)) throw new IOException("Cannot publish verified JAR");
                jarFile = null;
                Class<?> site = Class.forName("com.fongmi.android.tv.bean.Site");
                Object descriptor = site.getMethod("get", String.class, String.class).invoke(null, owner, owner);
                site.getMethod("setApi", String.class).invoke(descriptor, "csp_" + name);
                site.getMethod("setExt", String.class).invoke(descriptor, input.optString("ext", ""));
                site.getMethod("setJar", String.class).invoke(descriptor, artifact + ";md5;" + checksum);
                hostOwned = true;
                try { delegate = (Spider) site.getMethod("spider").invoke(descriptor); }
                catch (InvocationTargetException failure) {
                    if (failure.getCause() instanceof Exception) throw (Exception) failure.getCause();
                    throw failure;
                }
            } else {
                // Preserve the extended fully-qualified class form accepted by this host.
                ClassLoader loader = new DexClassLoader(jarFile.getAbsolutePath(), cache.getAbsolutePath(),
                    cache.getAbsolutePath(), getClass().getClassLoader());
                try { loader.loadClass(prefix + "Init").getMethod("init", Context.class).invoke(null, context); }
                catch (ClassNotFoundException | NoSuchMethodException absent) { /* Optional hook. */ }
                delegate = (Spider) loader.loadClass(name).getDeclaredConstructor().newInstance();
                delegate.siteKey = owner;
                delegate.net = net;
                delegate.local = new Local(owner);
                delegate.init(context, input.optString("ext", ""));
            }
            ClassLoader loader = delegate.getClass().getClassLoader();
            try { legacyProxy = loader.loadClass("com.github.catvod.spider.Proxy").getMethod("proxy", Map.class); }
            catch (ClassNotFoundException | NoSuchMethodException absent) { /* Instance proxy remains available. */ }
        } catch (Exception failure) { destroy(); throw failure; }
    }

    private static String digest(File file, String algorithm) throws Exception {
        MessageDigest hash = MessageDigest.getInstance(algorithm);
        try (InputStream stream = new FileInputStream(file)) {
            byte[] buffer = new byte[32768]; int count;
            while ((count = stream.read(buffer)) != -1) hash.update(buffer, 0, count);
        }
        StringBuilder out = new StringBuilder();
        for (byte value : hash.digest()) out.append(String.format(Locale.ROOT, "%02x", value & 255));
        return out.toString();
    }

    private String urls(String text) { return urls(text, false); }
    private String urls(String text, boolean xml) {
        if (text == null) return null;
        // Relative references must keep this adapter's proxy owner when a
        // manifest is subsequently forwarded through the host media relay.
        text = text.replaceAll("(?<![A-Za-z0-9:/])(/proxy\\?[^\\s\"\'<>]+)", "http://127.0.0.1:" + serverPort + "$1");
        Matcher matcher = URLS.matcher(text); StringBuffer out = new StringBuffer();
        while (matcher.find()) {
            String raw = matcher.group(); boolean escaped = xml || raw.contains("&amp;");
            Uri uri = Uri.parse(raw.replace("&amp;", "&"));
            String key = uri.getQueryParameter("siteKey");
            if (uri.getPort() == serverPort && (key == null || key.isEmpty())) {
                raw = uri.buildUpon().appendQueryParameter("siteKey", siteKey).appendQueryParameter("okLegacy", "1").build().toString();
            }
            if (uri.getPort() == serverPort && delegate != null && delegate.siteKey.equals(key)) {
                // Preserve duplicate parameters, their order, and any signed/encoded values.
                String[] fields = uri.getEncodedQuery().split("&", -1);
                for (int i = 0; i < fields.length; i++) {
                    String[] pair = fields[i].split("=", 2);
                    if (pair.length == 2 && "siteKey".equals(Uri.decode(pair[0])))
                        fields[i] = pair[0] + "=" + Uri.encode(siteKey);
                }
                raw = uri.buildUpon().encodedQuery(android.text.TextUtils.join("&", fields)).build().toString();
            }
            if (escaped) raw = raw.replace("&amp;", "&").replace("&", "&amp;");
            matcher.appendReplacement(out, Matcher.quoteReplacement(raw));
        }
        matcher.appendTail(out); return out.toString();
    }
    private Object rewrite(Object value) throws JSONException {
        if (value instanceof JSONObject) {
            JSONObject object = (JSONObject) value;
            Iterator<String> keys = object.keys();
            while (keys.hasNext()) { String key = keys.next(); object.put(key, rewrite(object.get(key))); }
        } else if (value instanceof JSONArray) {
            JSONArray array = (JSONArray) value;
            for (int i=0; i<array.length(); i++) array.put(i, rewrite(array.get(i)));
        } else if (value instanceof String) return urls((String)value);
        return value;
    }
    private String result(String raw) throws Exception {
        if (raw == null || raw.trim().isEmpty()) return raw;
        if (!raw.trim().startsWith("{") && !raw.trim().startsWith("[")) return urls(raw);
        try { return rewrite(new JSONTokener(raw).nextValue()).toString(); }
        catch (JSONException plainText) { return urls(raw); }
    }
    @Override public String homeContent(boolean f)throws Exception{return result(delegate.homeContent(f));}
    @Override public String homeVideoContent()throws Exception{return result(delegate.homeVideoContent());}
    @Override public String categoryContent(String t,String p,boolean f,HashMap<String,String> e)throws Exception{return result(delegate.categoryContent(t,p,f,e));}
    @Override public String detailContent(List<String> i)throws Exception{return result(delegate.detailContent(i));}
    @Override public String searchContent(String k,boolean q)throws Exception{return result(delegate.searchContent(k,q));}
    @Override public String searchContent(String k,boolean q,String p)throws Exception{return result(delegate.searchContent(k,q,p));}
    @Override public String playerContent(String f,String i,List<String> v)throws Exception{return result(delegate.playerContent(f,i,v));}
    @Override public String liveContent(String u)throws Exception{return result(delegate.liveContent(u));}
    @Override public boolean manualVideoCheck()throws Exception{return delegate.manualVideoCheck();}
    @Override public boolean isVideoFormat(String u)throws Exception{return delegate.isVideoFormat(u);}
    @Override public String action(String raw)throws Exception {
        JSONObject envelope = new JSONObject(raw);
        if (envelope.getInt("protocol") != 1) throw new IllegalArgumentException("Unknown adapter protocol");
        switch (envelope.getString("operation")) {
            case "info": return new JSONObject().put("siteKey",siteKey).toString();
            case "action": return result(delegate.action(envelope.getString("argument")));
            default: throw new IllegalArgumentException("Unknown adapter operation");
        }
    }
    @Override public Object[] proxy(Map<String,String> parameters)throws Exception {
        Map<String,String> values = new HashMap<>(parameters);
        Object[] response;
        if ("1".equals(values.remove("okLegacy"))) {
            values.remove("siteKey");
            if (legacyProxy == null) throw new IllegalStateException("Legacy proxy not exported");
            try { response = (Object[])legacyProxy.invoke(null,values); }
            catch (InvocationTargetException error) { if (error.getCause() instanceof Exception) throw (Exception)error.getCause(); throw error; }
        } else {
            if (siteKey.equals(values.get("siteKey"))) values.put("siteKey", delegate.siteKey);
            response = delegate.proxy(values);
        }
        if (response == null || response.length < 3) return response;
        String mime = String.valueOf(response[1]).toLowerCase(Locale.ROOT);
        if (!(response[2] instanceof InputStream) || !(mime.contains("mpegurl") || mime.contains("dash+xml"))) return response;
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        try (InputStream stream = (InputStream)response[2]) {
            byte[] buffer = new byte[8192]; int count;
            while ((count = stream.read(buffer)) != -1) {
                if (body.size()+count > 2*1024*1024) throw new IOException("Proxy manifest too large");
                body.write(buffer,0,count);
            }
        }
        byte[] rewritten = urls(new String(body.toByteArray(), StandardCharsets.UTF_8), mime.contains("dash+xml")).getBytes(StandardCharsets.UTF_8);
        Object[] copy = response.clone(); copy[2] = new ByteArrayInputStream(rewritten);
        if (copy.length > 3 && copy[3] instanceof Map) {
            Map<String,String> headers = new HashMap<>((Map<String,String>)copy[3]);
            headers.keySet().removeIf(key -> key.equalsIgnoreCase("Content-Length")); copy[3] = headers;
        }
        return copy;
    }
    @Override public synchronized void destroy() {
        Spider old = delegate; delegate = null; legacyProxy = null;
        try { if (old != null && !hostOwned) { try { old.destroy(); } finally { old.close(); } } }
        finally { if (jarFile != null) { jarFile.delete(); jarFile = null; } }
    }
}
