package com.okvideomac.dexbridge;

import java.lang.reflect.InvocationTargetException;
import java.util.HashMap;
import java.util.LinkedHashMap;

/** FongMi's public static Json/Mix parser ABI; no Spider instance required. */
final class JarParserInvoker {
    static Object invoke(ClassLoader loader, int type, String selector, String name,
                         String flag, String url,
                         LinkedHashMap<String, String> json,
                         LinkedHashMap<String, HashMap<String, String>> mix) throws Exception {
        if ((type != 2 && type != 3) || !selector.matches("[A-Za-z0-9_$]+")) {
            throw new IllegalArgumentException("Invalid JAR parser type or selector");
        }
        try {
            Class<?> parser = loader.loadClass("com.github.catvod.parser."
                    + (type == 2 ? "Json" : "Mix") + selector);
            return type == 2
                    ? parser.getMethod("parse", LinkedHashMap.class, String.class).invoke(null, json, url)
                    : parser.getMethod("parse", LinkedHashMap.class, String.class, String.class, String.class)
                        .invoke(null, mix, name, flag, url);
        } catch (ClassNotFoundException error) {
            throw new IllegalStateException("PARSER_CLASS_MISSING: " + selector, error);
        } catch (InvocationTargetException error) {
            Throwable cause = error.getCause();
            if (cause instanceof Exception) throw (Exception) cause;
            throw new IllegalStateException("JAR parser failed", cause);
        }
    }
}
