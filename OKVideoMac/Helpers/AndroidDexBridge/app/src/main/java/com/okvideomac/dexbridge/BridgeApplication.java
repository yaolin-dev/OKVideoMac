package com.okvideomac.dexbridge;

import android.app.Application;

import com.github.catvod.Init;

public final class BridgeApplication extends Application {
    private PluginHostApplication pluginHost;

    static android.content.Context pluginContext(android.content.Context context) {
        android.content.Context app = context.getApplicationContext();
        return app instanceof BridgeApplication ? ((BridgeApplication) app).pluginHost : app;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        pluginHost = new PluginHostApplication(this);
        Init.set(pluginHost);
        com.github.catvod.Runtime.set(this);
        com.github.catvod.utils.RuntimeModule.QUICKJS.registerBundled(new com.fongmi.quickjs.RuntimeEntry());
        com.github.catvod.utils.RuntimeModule.PYTHON.registerBundled(new com.fongmi.chaquo.RuntimeEntry());
        com.github.catvod.Runtime.setActivity(() -> {
            android.content.Context host = BridgeActivity.hostContext();
            return host instanceof android.app.Activity ? (android.app.Activity) host : null;
        });
        com.github.catvod.Runtime.setToast(text -> new android.os.Handler(android.os.Looper.getMainLooper()).post(
                () -> android.widget.Toast.makeText(this, text, android.widget.Toast.LENGTH_SHORT).show()));
        com.github.catvod.Runtime.setDialog(BridgeStructuredDialog::show);
    }
}
