package com.okvideomac.dexbridge;

import com.fongmi.quickjs.host.Host;
import java.util.concurrent.CompletableFuture;
import java.util.function.Function;
import dalvik.system.DexClassLoader;

/** The upstream class-based Spider, with host services scoped to its owner. */
final class BridgeJavaScriptSpider extends com.fongmi.quickjs.crawler.Spider {
    private final BridgeJavaScriptModule modules;

    BridgeJavaScriptSpider(BridgeJavaScriptDescriptor descriptor, DexClassLoader functions,
                           BridgeJavaScriptModule modules, BridgeSiteCookies cookies,
                           String scope, String configurationID, String artifactKey, String siteKey) {
        super(descriptor.rootURL, functions, new Host() {
            @Override public String storageScope(String ignored) { return scope; }
            @Override public long getCallTimeout() { return 45000; }
            @Override public String getCookie(String url) { return cookies.getCookie(url); }
            @Override public boolean setCookie(String url, String value) { return cookies.setCookie(url, value); }
            @Override public String getUserAgent() { return BridgeConfigurationWebView.userAgent(com.github.catvod.Runtime.context()); }
            @Override public boolean openWeb(String options) {
                BridgeActionActivity activity = BridgeActionActivity.currentActivity();
                String interaction = activity == null ? "" : activity.ownedInteractionID();
                BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.binding(interaction);
                if (owner == null || !owner.configurationID.equals(configurationID)
                        || !owner.jarKey.equals(artifactKey) || !owner.siteKey.equals(siteKey) || !owner.instanceKey.equals(scope)) return false;
                return BridgeConfigurationWebView.open(activity, interaction, BridgeProviderWebRequest.parse(options));
            }
            @Override public CompletableFuture<String> dialog(String options) { return dialog(options, null); }
            @Override public CompletableFuture<String> dialog(String options, Function<String, CompletableFuture<String>> callback) {
                BridgeActionActivity activity = BridgeActionActivity.currentActivity();
                String interaction = activity == null ? "" : activity.ownedInteractionID();
                BridgeProviderOwnerRegistry.Binding owner = BridgeProviderOwnerRegistry.binding(interaction);
                if (owner == null || !owner.configurationID.equals(configurationID)
                        || !owner.jarKey.equals(artifactKey) || !owner.siteKey.equals(siteKey) || !owner.instanceKey.equals(scope)
                        || !BridgeInteractionRegistry.ownsLatest(interaction) || BridgeInteractionRegistry.terminal(interaction)) {
                    return com.github.catvod.utils.Task.failedFuture(
                            new IllegalStateException("JavaScript dialog requires an active interaction for this provider"));
                }
                return BridgeStructuredDialog.showOwned(activity, options, callback);
            }
        }, modules);
        this.modules = modules;
    }

    @Override public void close() {
        modules.close();
        super.close();
    }

    @Override public void destroy() {
        try { super.destroy(); }
        finally { modules.close(); }
    }
}
