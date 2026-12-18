package com.dylibso.chicory.runtime;

import com.dylibso.chicory.runtime.internal.GcRefStore;
import com.dylibso.chicory.wasm.types.MutabilityType;
import com.dylibso.chicory.wasm.types.TypeSection;
import com.dylibso.chicory.wasm.types.ValType;
import com.dylibso.chicory.wasm.types.Value;
import com.dylibso.chicory.wasm.types.ValueType;

public class GlobalInstance {
    private long valueLow;
    private long valueHigh;
    private final ValType valType;
    private Instance instance;
    private GcRefStore referenceHeap;
    private Object referenceRoot;
    private TypeSection typeContext;
    private final MutabilityType mutabilityType;

    public GlobalInstance(Value value) {
        this(value, MutabilityType.Const);
    }

    public GlobalInstance(Value value, MutabilityType mutabilityType) {
        this.valueLow = value.raw();
        this.valueHigh = 0;
        this.valType = value.type();
        this.mutabilityType = mutabilityType;
    }

    /**
     * @deprecated use {@link #GlobalInstance(long, long, ValType, MutabilityType)}
     */
    @Deprecated(since = "1.3.0")
    public GlobalInstance(
            long valueLow, long valueHigh, ValueType valueType, MutabilityType mutabilityType) {
        this.valueLow = valueLow;
        this.valueHigh = valueHigh;
        this.valType = valueType.toValType();
        this.mutabilityType = mutabilityType;
    }

    public GlobalInstance(
            long valueLow, long valueHigh, ValType valType, MutabilityType mutabilityType) {
        this.valueLow = valueLow;
        this.valueHigh = valueHigh;
        this.valType = valType;
        this.mutabilityType = mutabilityType;
    }

    public long getValueLow() {
        return valueLow;
    }

    public long getValueHigh() {
        return valueHigh;
    }

    public long getValue() {
        return valueLow;
    }

    public ValType getType() {
        return valType;
    }

    public void setValue(Value value) {
        // globals can not be type polimorphic
        assert (value.type() == valType);
        this.valueLow = value.raw();
        updateRoot();
    }

    public void setValue(long value) {
        this.valueLow = value;
        updateRoot();
    }

    public void setValueLow(long value) {
        this.valueLow = value;
        updateRoot();
    }

    public void setValueHigh(long value) {
        this.valueHigh = value;
    }

    public Instance getInstance() {
        return instance;
    }

    public TypeSection typeContext() {
        return typeContext;
    }

    public void typeContext(TypeSection types) {
        typeContext = types;
        updateRoot();
    }

    public void bindReferences(GcRefStore heap) {
        referenceHeap = heap;
        updateRoot();
    }

    private void updateRoot() {
        if (referenceHeap != null && (valType.typeIdx() < 0 || typeContext != null))
            referenceRoot = referenceHeap.root(instance, valType, typeContext, valueLow);
    }

    public void setInstance(Instance instance) {
        this.instance = instance;
        this.typeContext = instance == null ? null : instance.module().typeSection();
        if (instance != null) bindReferences(instance.gcReferences());
    }

    public MutabilityType getMutabilityType() {
        return mutabilityType;
    }
}
