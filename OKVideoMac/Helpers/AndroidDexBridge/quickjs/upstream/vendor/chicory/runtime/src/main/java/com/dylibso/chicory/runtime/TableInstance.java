package com.dylibso.chicory.runtime;

import static com.dylibso.chicory.wasm.types.Value.REF_NULL_VALUE;

import com.dylibso.chicory.runtime.internal.GcRefStore;
import com.dylibso.chicory.wasm.ChicoryException;
import com.dylibso.chicory.wasm.UninstantiableException;
import com.dylibso.chicory.wasm.types.Table;
import com.dylibso.chicory.wasm.types.TableLimits;
import com.dylibso.chicory.wasm.types.TypeSection;
import com.dylibso.chicory.wasm.types.ValType;

import java.util.Arrays;

public class TableInstance {
    private TypeSection typeSection;

    private final Table table;
    private Instance[] instances;
    private int[] refs;
    private Object[] referenceRoots;
    private GcRefStore referenceHeap;

    public TableInstance(Table table, int initialValue) {
        this(table, initialValue, null);
    }

    public TableInstance(Table table, int initialValue, Instance instance) {
        if (initialValue == REF_NULL_VALUE || table.elementType().equals(ValType.ExternRef)) {
            instance = null;
        } else if (table.elementType().equals(ValType.FuncRef) && instance != null) {
            FunctionReference reference = instance.functionReference(initialValue);
            initialValue = reference.index();
            instance = reference.instance();
        }
        this.table =
                new Table(
                        table.elementType(),
                        new TableLimits(
                                table.limits().min(),
                                table.limits().max(),
                                table.limits().shared()),
                        table.initialize());
        this.instances = new Instance[(int) table.limits().min()];
        Arrays.fill(instances, instance);
        refs = new int[(int) table.limits().min()];
        Arrays.fill(refs, initialValue);
        referenceRoots = new Object[refs.length];
    }

    public TypeSection typeContext() {
        return typeSection;
    }

    void typeContext(TypeSection types) {
        this.typeSection = types;
        updateRoots();
    }

    public void bindReferences(GcRefStore heap) {
        referenceHeap = heap;
        updateRoots();
    }

    private void updateRoots() {
        if (referenceHeap == null || elementType().typeIdx() >= 0 && typeSection == null) return;
        for (int i = 0; i < refs.length; i++)
            referenceRoots[i] =
                    referenceHeap.root(instances[i], elementType(), typeSection, refs[i]);
    }

    public boolean holdsFunctions() {
        ValType type = elementType();
        if (!type.isReference()) return false;
        int heap = type.typeIdx();
        return heap == ValType.TypeIdxCode.FUNC.code()
                || heap == ValType.TypeIdxCode.NOFUNC.code()
                || heap >= 0 && typeSection != null && typeSection.getType(heap) != null;
    }

    public int size() {
        return refs.length;
    }

    public ValType elementType() {
        return table.elementType();
    }

    public TableLimits limits() {
        return table.limits();
    }

    public int grow(int size, int value, Instance instance) {
        var oldSize = refs.length;
        var targetSize = oldSize + size;
        if (size < 0 || size > limits().max() - oldSize || size > Integer.MAX_VALUE - oldSize) {
            return -1;
        }
        if (value == REF_NULL_VALUE || elementType().equals(ValType.ExternRef)) {
            instance = null;
        } else if (holdsFunctions() && instance != null) {
            FunctionReference reference = instance.functionReference(value);
            value = reference.index();
            instance = reference.instance();
        }
        var newRefs = Arrays.copyOf(refs, targetSize);
        Arrays.fill(newRefs, oldSize, targetSize, value);
        var newInstances = Arrays.copyOf(instances, targetSize);
        Arrays.fill(newInstances, oldSize, targetSize, instance);
        refs = newRefs;
        instances = newInstances;
        referenceRoots = Arrays.copyOf(referenceRoots, targetSize);
        updateRoots();
        table.limits().grow(size);
        return oldSize;
    }

    public int ref(int index) {
        if (index < 0 || index >= this.refs.length) {
            throw new ChicoryException("undefined element");
        }
        return this.refs[index];
    }

    public int requiredRef(int index) {
        int ref = ref(index);
        if (ref == REF_NULL_VALUE) {
            throw new ChicoryException("uninitialized element " + index);
        }
        return ref;
    }

    public void setRef(int index, int value, Instance instance) {
        if (index < 0 || index >= this.refs.length || index >= this.instances.length) {
            throw new UninstantiableException("out of bounds table access");
        }
        if (value == REF_NULL_VALUE || elementType().equals(ValType.ExternRef)) {
            instance = null;
        } else if (holdsFunctions() && instance != null) {
            FunctionReference reference = instance.functionReference(value);
            value = reference.index();
            instance = reference.instance();
        }
        this.refs[index] = value;
        this.instances[index] = instance;
        if (referenceHeap != null && (elementType().typeIdx() < 0 || typeSection != null))
            referenceRoots[index] = referenceHeap.root(instance, elementType(), typeSection, value);
    }

    public Instance instance(int index) {
        return instances[index];
    }

    public void reset() {
        for (int i = 0; i < refs.length; i++) {
            this.refs[i] = REF_NULL_VALUE;
            this.instances[i] = null;
            this.referenceRoots[i] = null;
        }
    }
}
