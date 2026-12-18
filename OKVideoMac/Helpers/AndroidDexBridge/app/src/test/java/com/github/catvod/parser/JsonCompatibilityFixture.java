package com.github.catvod.parser;
import java.util.LinkedHashMap;
public class JsonCompatibilityFixture {
    public static Object parse(LinkedHashMap<String, String> parsers, String url) {
        return parsers.get("json") + "|" + url;
    }
}
