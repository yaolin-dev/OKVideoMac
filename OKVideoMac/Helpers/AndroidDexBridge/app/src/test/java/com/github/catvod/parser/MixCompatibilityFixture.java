package com.github.catvod.parser;
import java.util.LinkedHashMap;
import java.util.HashMap;
public class MixCompatibilityFixture {
    public static Object parse(LinkedHashMap<String, HashMap<String, String>> parsers, String name, String flag, String url) {
        return name + "|" + flag + "|" + url + "|" + parsers.get("web").get("type");
    }
}
