package com.okvideomac.dexbridge;

/** Shared by the real DEX loader and its JVM contract tests. */
final class SpiderClassResolver {
    static Object instantiate(ClassLoader loader, String api) throws Exception {
        if (api == null || !api.startsWith("csp_") || api.length() == 4) {
            throw new IllegalArgumentException("Only csp_ Java/Dex APIs are allowed");
        }
        try {
            return loader.loadClass("com.github.catvod.spider." + api.substring(4))
                    .getDeclaredConstructor().newInstance();
        } catch (ClassNotFoundException error) {
            throw new IllegalStateException("SPIDER_CLASS_MISSING: " + api, error);
        }
    }

    private SpiderClassResolver() {}
}
