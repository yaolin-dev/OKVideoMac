package com.fongmi.chaquo;

import androidx.annotation.Keep;

/** Optional host source transport; null denotes a missing dependency (HTTP 404). */
@Keep
public interface SourceLoader extends AutoCloseable {
    byte[] read(String url) throws Exception;
    @Override void close();
}
