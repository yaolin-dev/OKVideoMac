package com.dylibso.chicory.runtime;

import com.dylibso.chicory.wasm.InvalidException;
import com.dylibso.chicory.wasm.types.TypeSection;
import com.dylibso.chicory.wasm.types.ValType;

import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.Map;

/** Function addresses shared by the instances of one embedding store. */
public final class FunctionReferenceStore {
    private final Map<Integer, FunctionReference> references = new HashMap<>();
    private final Map<Instance, Map<Integer, Integer>> addresses = new IdentityHashMap<>();
    private int next = -2;

    public int register(Instance instance, int function) {
        FunctionReference reference = instance.functionReference(function);
        Map<Integer, Integer> functions =
                addresses.computeIfAbsent(reference.instance(), ignored -> new HashMap<>());
        Integer previous = functions.get(reference.index());
        if (previous != null) {
            return previous;
        }
        if (next == Integer.MIN_VALUE) {
            throw new InvalidException("WASM function reference addresses exhausted");
        }
        int address = next--;
        references.put(address, reference);
        functions.put(reference.index(), address);
        return address;
    }

    public boolean accepts(long address, ValType type, TypeSection target) {
        if (address == -1) return type.isNullable();
        return matches(address, target, type.typeIdx());
    }

    public boolean matches(long address, TypeSection target, int heap) {
        FunctionReference reference = get((int) address);
        if (heap == ValType.FuncRef.typeIdx()) return true;
        if (heap < 0 || target == null) return false;
        var types = reference.instance().module().typeSection();
        for (int index = reference.instance().functionType(reference.index()); index >= 0; ) {
            if (TypeSection.crossModuleCanonicallyEquivalent(types, index, target, heap))
                return true;
            int[] parents = types.getSubType(index).typeIdx();
            index = parents.length == 0 ? -1 : parents[0];
        }
        return false;
    }

    public FunctionReference get(int address) {
        FunctionReference reference = references.get(address);
        if (reference == null) {
            throw new InvalidException("Unknown WASM function reference");
        }
        return reference;
    }

    public void release(Instance instance) {
        Map<Integer, Integer> functions = addresses.remove(instance);
        if (functions != null) {
            functions.values().forEach(references::remove);
        }
    }

    public void clear() {
        references.clear();
        addresses.clear();
    }
}
