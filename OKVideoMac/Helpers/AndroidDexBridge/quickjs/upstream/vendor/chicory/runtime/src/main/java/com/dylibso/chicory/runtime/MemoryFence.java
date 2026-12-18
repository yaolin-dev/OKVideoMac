package com.dylibso.chicory.runtime;

import java.util.concurrent.atomic.AtomicInteger;

final class MemoryFence {
    private static final AtomicInteger VALUE = new AtomicInteger();

    private MemoryFence() {}

    static void full() {
        VALUE.getAndAdd(0);
    }
}
