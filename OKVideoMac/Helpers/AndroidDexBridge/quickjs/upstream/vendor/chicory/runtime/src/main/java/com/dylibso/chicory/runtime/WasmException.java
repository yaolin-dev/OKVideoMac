package com.dylibso.chicory.runtime;

import com.dylibso.chicory.runtime.internal.GcRefStore;
import com.dylibso.chicory.wasm.types.ValType;

public class WasmException extends RuntimeException implements WasmGcRef {
    private final int tagIdx;
    private final long[] args;
    private final Instance instance;
    private final TagInstance tag;
    private GcRefStore store;
    private GcRefStore.Handle reference;

    public WasmException(Instance instance, int tagIdx, long[] args) {
        this.instance = instance;
        this.tagIdx = tagIdx;
        this.tag = instance.tag(tagIdx);
        this.args = args.clone();
        this.setStackTrace(new StackTraceElement[0]);
    }

    public WasmException(TagInstance tag, long[] args) {
        super(null, null, false, false);
        this.instance = null;
        this.tagIdx = -1;
        this.tag = tag;
        this.args = args.clone();
    }

    public TagInstance tag() {
        return tag;
    }

    @Override
    public int typeIdx() {
        return ValType.ExnRef.typeIdx();
    }

    public int address(GcRefStore heap) {
        if (reference != null) {
            if (store != heap)
                throw new IllegalArgumentException("Exception belongs to another WASM store");
            return reference.address();
        }
        int address = heap.put(tag.typeContext(), this);
        reference = heap.retain(address);
        store = heap;
        return address;
    }

    public Instance instance() {
        return instance;
    }

    public int tagIdx() {
        return tagIdx;
    }

    public long[] args() {
        return args;
    }
}
