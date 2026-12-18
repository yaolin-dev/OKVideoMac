package com.github.catvod.spider;

import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inspector.WindowInspector;
import com.github.catvod.crawler.Spider;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Callable;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

/** Inserts user-submitted text into the currently focused editor of the upstream app. */
public final class OKVideoText extends Spider {
    private static View editor() {
        for (View root : WindowInspector.getGlobalWindowViews()) {
            if (!root.hasWindowFocus()) continue;
            View focused = root.findFocus();
            if (focused != null && focused.onCheckIsTextEditor()) return focused;
        }
        throw new IllegalStateException("No focused editor");
    }

    private static <T> T onMain(Callable<T> operation) throws Exception {
        FutureTask<T> task = new FutureTask<>(operation);
        Handler main = new Handler(Looper.getMainLooper());
        if (!main.post(task)) throw new IllegalStateException("Input unavailable");
        try { return task.get(3, TimeUnit.SECONDS); }
        finally { task.cancel(false); main.removeCallbacks(task); }
    }

    @Override public String action(String address) throws Exception {
        View target = onMain(OKVideoText::editor);
        URL url = new URL(address);
        if (!"http".equals(url.getProtocol()) || !"127.0.0.1".equals(url.getHost())
                || url.getPort() < 1 || url.getUserInfo() != null)
            throw new IllegalArgumentException("Invalid input channel");
        HttpURLConnection connection = (HttpURLConnection) url.openConnection(java.net.Proxy.NO_PROXY);
        connection.setConnectTimeout(3000);
        connection.setReadTimeout(3000);
        connection.setUseCaches(false);
        connection.setInstanceFollowRedirects(false);
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try {
            if (connection.getResponseCode() != 200) throw new IllegalStateException("Input expired");
            try (InputStream stream = connection.getInputStream()) {
                byte[] buffer = new byte[2048];
                int count;
                while ((count = stream.read(buffer)) != -1) {
                    if (bytes.size() + count > 16384) throw new IllegalArgumentException("Input too long");
                    bytes.write(buffer, 0, count);
                }
            }
        } finally { connection.disconnect(); }
        if (bytes.size() == 0) throw new IllegalArgumentException("Input empty");
        String text = new String(bytes.toByteArray(), StandardCharsets.UTF_8);
        return onMain(() -> {
            if (editor() != target) throw new IllegalStateException("Focus changed");
            InputConnection input = target.onCreateInputConnection(new EditorInfo());
            if (input == null || !input.commitText(text, 1)) throw new IllegalStateException("Input rejected");
            return "true";
        });
    }
}
