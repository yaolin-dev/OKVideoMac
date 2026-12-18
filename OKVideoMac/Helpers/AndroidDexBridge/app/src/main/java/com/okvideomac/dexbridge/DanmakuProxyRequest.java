package com.okvideomac.dexbridge;

import java.net.URI;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.util.LinkedHashMap;
import java.util.Map;

final class DanmakuProxyRequest {
    static Map<String, String> parameters(String template, String name, String episode) throws Exception {
        template = template.replaceAll("(?i)%7b", "{").replaceAll("(?i)%7d", "}");
        boolean get = template.contains("{name}") || template.contains("{episode}");
        URI uri = new URI(template.replace("{name}", URLEncoder.encode(name, "UTF-8"))
                .replace("{episode}", URLEncoder.encode(episode, "UTF-8")));
        String host = uri.getHost();
        if (!"http".equalsIgnoreCase(uri.getScheme())
                || !("127.0.0.1".equals(host) || "localhost".equals(host) || "[::1]".equals(host))
                || uri.getPort() < 9978 || uri.getPort() > 9998
                || !"/proxy".equals(uri.getPath())) {
            throw new IllegalArgumentException("Unsupported Android danmaku proxy address");
        }
        Map<String, String> parameters = new LinkedHashMap<>();
        String query = uri.getRawQuery();
        if (query != null) for (String field : query.split("&")) {
            String[] pair = field.split("=", 2);
            parameters.put(URLDecoder.decode(pair[0], "UTF-8"), pair.length == 2 ? URLDecoder.decode(pair[1], "UTF-8") : "");
        }
        if (!"danmaku".equals(parameters.get("do"))) {
            throw new IllegalArgumentException("Only the declared danmaku proxy is supported");
        }
        if (!get) { parameters.put("name", name); parameters.put("episode", episode); }
        return parameters;
    }
}
