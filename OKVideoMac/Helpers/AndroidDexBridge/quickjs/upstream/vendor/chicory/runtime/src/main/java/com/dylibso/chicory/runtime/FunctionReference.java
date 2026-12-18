package com.dylibso.chicory.runtime;

public final class FunctionReference {
    private final Instance instance;
    private final int index;

    FunctionReference(Instance instance, int index) {
        this.instance = instance;
        this.index = index;
    }

    public Instance instance() {
        return instance;
    }

    public int index() {
        return index;
    }
}
