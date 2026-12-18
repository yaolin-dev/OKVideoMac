package com.okvideomac.dexbridge;

/** Isolated UI test surface: no RPC server or provider state is started. */
public final class BridgeDialogFixtureActivity extends android.app.Activity {
    @Override public void onCreate(android.os.Bundle state) {
        super.onCreate(state);
        android.widget.TextView label = new android.widget.TextView(this);
        label.setText("CatVod dialog compatibility fixture");
        setContentView(label);
    }
}
