package com.dylibso.chicory.runtime;

import com.dylibso.chicory.wasm.types.FunctionType;
import com.dylibso.chicory.wasm.types.TagType;
import com.dylibso.chicory.wasm.types.TypeSection;

public class TagInstance {

    private final TagType tag;
    private FunctionType type;
    private TypeSection typeContext;

    public TagInstance(FunctionType type) {
        this.tag = null;
        this.type = type;
    }

    public TypeSection typeContext() {
        return typeContext;
    }

    public void typeContext(TypeSection types) {
        typeContext = types;
    }

    public TagInstance(TagType tag) {
        this.tag = tag;
    }

    public TagInstance(TagType tag, FunctionType type) {
        this.tag = tag;
        this.type = type;
    }

    public TagType tagType() {
        return tag;
    }

    public void setType(FunctionType type) {
        this.type = type;
    }

    public FunctionType type() {
        return type;
    }
}
