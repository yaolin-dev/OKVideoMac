package com.okvideomac.dexbridge;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.*;

/** Rebind every HTTP child to the same media session, including keys and tracks. */
final class HLSManifest {
    interface Registrar { String register(String url, Map<String, String> variables) throws IOException; }
    private static final Pattern URI_ATTRIBUTE = Pattern.compile("(^|,)URI=\"([^\"]*)\"");
    private static final Pattern VARIABLE = Pattern.compile("\\{\\$([A-Za-z0-9_-]+)\\}");
    static boolean isHLS(String type, String url) {
        String mime = type == null ? "" : type.toLowerCase(Locale.ROOT).split(";", 2)[0].trim();
        if (mime.equals("application/vnd.apple.mpegurl") || mime.equals("application/x-mpegurl") || mime.equals("audio/mpegurl") || mime.equals("audio/x-mpegurl")) return true;
        try { return new URI(url).getPath().toLowerCase(Locale.ROOT).endsWith(".m3u8"); } catch (Exception ignored) { return false; }
    }
    static final class Probe {
        final InputStream stream;
        final boolean hls;
        Probe(InputStream stream, boolean hls) { this.stream = stream; this.hls = hls; }
    }
    static Probe probe(InputStream stream, String type, String url) throws IOException {
        if (isHLS(type, url)) return new Probe(stream, true);
        PushbackInputStream input = new PushbackInputStream(stream, 7);
        byte[] prefix = new byte[7]; int size = 0;
        while (size < prefix.length) { int count = input.read(prefix, size, prefix.length - size); if (count < 0) break; size += count; }
        input.unread(prefix, 0, size);
        return new Probe(input, size == 7 && new String(prefix, StandardCharsets.US_ASCII).equals("#EXTM3U"));
    }
    static byte[] rewrite(InputStream stream, String base, Map<String, String> inherited, Registrar registrar) throws IOException {
        byte[] bytes;
        try (InputStream input = stream; ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192]; int count;
            while ((count = input.read(buffer)) >= 0) {
                if (output.size() + count > 4 * 1024 * 1024) throw new IOException("HLS manifest exceeds size limit");
                output.write(buffer, 0, count);
            }
            bytes = output.toByteArray();
        }
        String text = new String(bytes, StandardCharsets.UTF_8);
        if (!Arrays.equals(bytes, text.getBytes(StandardCharsets.UTF_8)) || text.indexOf('\0') >= 0) throw new IOException("Invalid HLS encoding");
        String[] lines = text.replace("\r\n", "\n").split("\n", -1);
        if (lines.length > 65536 || lines.length == 0 || !lines[0].trim().equals("#EXTM3U")) throw new IOException("Invalid HLS manifest");
        Map<String, String> variables = new LinkedHashMap<>();
        StringBuilder result = new StringBuilder(text.length());
        for (String line : lines) {
            String value = line.trim();
            if (value.startsWith("#EXT-X-CONTENT-STEERING:")) throw new IOException("HLS content steering is not supported with source network policy");
            if (value.startsWith("#EXT-X-DEFINE:")) {
                Map<String, String> attrs = attributes(value.substring(value.indexOf(':') + 1));
                String name = attrs.get("NAME"), replacement = attrs.get("VALUE");
                if (attrs.containsKey("IMPORT")) { name = attrs.get("IMPORT"); replacement = inherited.get(name); }
                else if (attrs.containsKey("QUERYPARAM")) { name = attrs.get("QUERYPARAM"); replacement = query(base, name); }
                if (name == null || !name.matches("[A-Za-z0-9_-]{1,128}") || replacement == null || variables.size() >= 128)
                    throw new IOException("Invalid HLS variable definition");
                variables.put(name, expand(replacement, variables));
                continue;
            }
            if (!value.isEmpty() && !value.startsWith("#")) value = rebind(value, base, variables, registrar);
            else if (value.startsWith("#EXT")) {
                int colon = value.indexOf(':');
                if (colon >= 0) {
                    String prefix = value.substring(0, colon + 1), attributes = value.substring(colon + 1);
                    Matcher matcher = URI_ATTRIBUTE.matcher(attributes); StringBuffer rewritten = new StringBuffer();
                    while (matcher.find()) matcher.appendReplacement(rewritten, Matcher.quoteReplacement(matcher.group(1) + "URI=\"" + rebind(matcher.group(2), base, variables, registrar) + "\""));
                    matcher.appendTail(rewritten);
                    if (Pattern.compile("(^|,)URI=(?!\")").matcher(attributes).find()) throw new IOException("Invalid HLS URI attribute");
                    value = prefix + rewritten;
                }
            }
            result.append(value).append('\n');
        }
        return result.toString().getBytes(StandardCharsets.UTF_8);
    }
    private static String rebind(String value, String base, Map<String, String> variables, Registrar registrar) throws IOException {
        value = expand(value, variables);
        try {
            URI resolved = new URI(base).resolve(value);
            String scheme = resolved.getScheme();
            if ("data".equalsIgnoreCase(scheme) || "skd".equalsIgnoreCase(scheme)) return value;
            if (!("http".equalsIgnoreCase(scheme) || "https".equalsIgnoreCase(scheme)) || resolved.getHost() == null || resolved.getUserInfo() != null)
                throw new IOException("Unsupported HLS resource URL");
            return registrar.register(resolved.toString(), Collections.unmodifiableMap(new LinkedHashMap<>(variables)));
        } catch (URISyntaxException | IllegalArgumentException error) { throw new IOException("Invalid HLS resource URL"); }
    }
    private static String expand(String value, Map<String, String> variables) throws IOException {
        for (int pass = 0; pass < 16; pass++) {
            Matcher matcher = VARIABLE.matcher(value); if (!matcher.find()) {
                if (value.contains("{$")) throw new IOException("Invalid HLS variable reference");
                return value;
            }
            StringBuffer result = new StringBuffer();
            do {
                String replacement = variables.get(matcher.group(1));
                if (replacement == null) throw new IOException("Missing HLS variable");
                matcher.appendReplacement(result, Matcher.quoteReplacement(replacement));
            } while (matcher.find());
            matcher.appendTail(result); value = result.toString();
            if (value.length() > 16384) throw new IOException("HLS resource exceeds size limit");
        }
        throw new IOException("Cyclic HLS variables");
    }
    private static Map<String, String> attributes(String input) throws IOException {
        Matcher matcher = Pattern.compile("([A-Z-]+)=\"([^\"]*)\"(?:,|$)").matcher(input);
        Map<String, String> result = new HashMap<>(); int end = 0;
        while (matcher.find()) {
            if (matcher.start() != end || result.put(matcher.group(1), matcher.group(2)) != null) throw new IOException("Invalid HLS definition");
            end = matcher.end();
        }
        if (end != input.length()) throw new IOException("Invalid HLS definition");
        return result;
    }
    private static String query(String url, String name) throws IOException {
        try {
            String query = new URI(url).getRawQuery(); if (query == null) return null;
            for (String item : query.split("&")) {
                String[] pair = item.split("=", 2);
                if (URLDecoder.decode(pair[0], "UTF-8").equals(name)) return pair.length == 2 ? URLDecoder.decode(pair[1], "UTF-8") : "";
            }
            return null;
        } catch (URISyntaxException | IllegalArgumentException error) { throw new IOException("Invalid HLS query"); }
    }
}
