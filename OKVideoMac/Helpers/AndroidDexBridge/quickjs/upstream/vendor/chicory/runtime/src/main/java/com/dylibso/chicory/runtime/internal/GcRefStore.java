package com.dylibso.chicory.runtime.internal;

import com.dylibso.chicory.runtime.Instance;
import com.dylibso.chicory.runtime.TrapException;
import com.dylibso.chicory.runtime.WasmArray;
import com.dylibso.chicory.runtime.WasmException;
import com.dylibso.chicory.runtime.WasmGcRef;
import com.dylibso.chicory.runtime.WasmI31Ref;
import com.dylibso.chicory.runtime.WasmStruct;
import com.dylibso.chicory.wasm.InvalidException;
import com.dylibso.chicory.wasm.types.TypeSection;
import com.dylibso.chicory.wasm.types.ValType;
import com.dylibso.chicory.wasm.types.Value;

import java.lang.ref.ReferenceQueue;
import java.lang.ref.WeakReference;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.WeakHashMap;
import java.util.function.LongConsumer;
import java.util.function.LongFunction;

/** Shared embedding heap. Collection only runs after all machine calls have exited. */
public final class GcRefStore {
    private static final int SWEEP_INTERVAL = 4096;
    private final Map<Integer, HeapReference> values = new HashMap<>();
    private final Map<Integer, Entry> arena = new HashMap<>();
    private final List<Object> transientRoots = new ArrayList<>();
    private final List<Object> returned = new ArrayList<>();
    private final ReferenceQueue<Entry> queue = new ReferenceQueue<>();
    private final LongFunction<Object> externalRoot;
    private final LongFunction<Object> functionRoot;
    private final Map<Instance, Boolean> instances = new WeakHashMap<>();
    private final Map<Handle, Boolean> handles = new WeakHashMap<>();
    private final LongConsumer allocationCheck;
    private int next = -2;
    private int allocations;
    private int calls;
    private long bytes;

    public GcRefStore() {
        this(requested -> {});
    }

    public GcRefStore(LongConsumer allocationCheck) {
        this(allocationCheck, value -> null, value -> null);
    }

    public GcRefStore(
            LongConsumer allocationCheck,
            LongFunction<Object> externalRoot,
            LongFunction<Object> functionRoot) {
        this.allocationCheck = allocationCheck;
        this.externalRoot = externalRoot;
        this.functionRoot = functionRoot;
    }

    public void attach(Instance instance) {
        instances.put(instance, true);
    }

    public void enter() {
        calls++;
    }

    public void leave() {
        calls--;
    }

    public void checkAllocation(int length) {
        if (length < 0) throw new TrapException("array size out of bounds");
        drain();
        allocationCheck.accept(bytes + 128L + 16L * length);
    }

    public int put(Instance owner, WasmGcRef value) {
        return put(owner.module().typeSection(), value, owner);
    }

    public int put(TypeSection types, WasmGcRef value) {
        return put(types, value, null);
    }

    private int put(TypeSection types, WasmGcRef value, Instance owner) {
        int slots =
                value instanceof WasmStruct
                        ? ((WasmStruct) value).fieldCount()
                        : value instanceof WasmArray
                                ? ((WasmArray) value).length()
                                : value instanceof WasmException
                                        ? ((WasmException) value).args().length
                                        : 0;
        checkAllocation(slots);
        if (next == Integer.MIN_VALUE) throw new InvalidException("WASM GC addresses exhausted");
        int address = next--;
        Entry entry = new Entry(address, types, value, owner, 128L + 16L * slots);
        entry.refresh();
        values.put(address, new HeapReference(entry));
        arena.put(address, entry);
        bytes += entry.bytes;
        allocations++;
        return address;
    }

    public WasmGcRef get(int address) {
        Entry value = find(address);
        if (value != null) arena.put(address, value);
        return value == null ? null : value.value;
    }

    public Handle retain(int address) {
        Entry value = find(address);
        if (value == null) throw new InvalidException("Unknown WASM GC reference");
        Handle handle = new Handle(value);
        handles.put(handle, true);
        return handle;
    }

    public final class Handle implements AutoCloseable {
        private Entry value;
        private boolean closed;

        private Handle(Entry value) {
            this.value = value;
        }

        public int address() {
            if (closed) throw new IllegalStateException("WASM GC reference is closed");
            return value.address;
        }

        @Override
        public void close() {
            closed = true;
            value = null;
            handles.remove(this);
        }
    }

    public boolean accepts(long address, ValType type, TypeSection types) {
        return address == Value.REF_NULL_VALUE
                ? type.isNullable()
                : matches(address, types, type.typeIdx());
    }

    public boolean matches(long address, TypeSection target, int heap) {
        if (Value.isI31(address))
            return heap < 0 && ValType.heapTypeSubtype(ValType.I31Ref.typeIdx(), heap, target);
        if (address >= 0) return heap == ValType.AnyRef.typeIdx();
        Entry value = find((int) address);
        if (value == null) return false;
        int actual = value.value.typeIdx();
        if (heap < 0) return ValType.heapTypeSubtype(actual, heap, value.types);
        for (int index = actual; index >= 0; ) {
            if (TypeSection.crossModuleCanonicallyEquivalent(value.types, index, target, heap))
                return true;
            int[] parents = value.types.getSubType(index).typeIdx();
            index = parents.length == 0 ? -1 : parents[0];
        }
        return false;
    }

    public static boolean isGcRefId(long value) {
        return value < -1 && value >= Integer.MIN_VALUE && !Value.isI31(value);
    }

    public static boolean isGcType(ValType type, TypeSection types) {
        if (!type.isReference()) return false;
        int heap = type.typeIdx();
        return heap != ValType.TypeIdxCode.EXTERN.code()
                && heap != ValType.TypeIdxCode.NOEXTERN.code()
                && heap != ValType.TypeIdxCode.FUNC.code()
                && heap != ValType.TypeIdxCode.NOFUNC.code()
                && !type.equals(ValType.ExnRef)
                && (heap < 0 || types.getType(heap) == null);
    }

    public static final class Snapshot {
        private final Set<Integer> objects = new HashSet<>();
        private final Set<Integer> externals = new HashSet<>();
        private final Set<Integer> functions = new HashSet<>();

        public Set<Integer> externals() {
            return Set.copyOf(externals);
        }

        public Set<Integer> functions() {
            return Set.copyOf(functions);
        }
    }

    public Snapshot snapshot(Instance instance) {
        Snapshot result = new Snapshot();
        TypeSection types = instance.module().typeSection();
        for (int i = 0; i < instance.globalCount(); i++) {
            var global = instance.global(i);
            TypeSection owner =
                    global == null || global.typeContext() == null ? types : global.typeContext();
            if (global != null
                    && global.getType().isReference()
                    && global.getType().typeIdx() != ValType.FuncRef.typeIdx()
                    && global.getType().typeIdx() != ValType.NoFuncRef.typeIdx()
                    && (global.getType().typeIdx() < 0
                            || owner.getType(global.getType().typeIdx()) == null))
                trace(result, global.getValueLow());
        }
        for (int i = 0; i < instance.tableCount(); i++) {
            var table = instance.table(i);
            if (!table.holdsFunctions())
                for (int j = 0; j < table.size(); j++) trace(result, table.ref(j));
        }
        return result;
    }

    public Snapshot snapshot(long address) {
        Snapshot result = new Snapshot();
        trace(result, address);
        return result;
    }

    private void trace(Snapshot roots, long address) {
        ArrayDeque<Long> pending = new ArrayDeque<>();
        pending.add(address);
        while (!pending.isEmpty()) {
            long value = pending.removeLast();
            if (value == Value.REF_NULL_VALUE || Value.isI31(value)) continue;
            if (value >= 0) {
                roots.externals.add((int) value);
                continue;
            }
            int id = (int) value;
            if (!roots.objects.add(id)) continue;
            Entry entry = find(id);
            if (entry == null || entry.value instanceof WasmI31Ref) continue;
            if (entry.value instanceof WasmStruct) {
                WasmStruct object = (WasmStruct) entry.value;
                var fields =
                        entry.types
                                .getSubType(object.typeIdx())
                                .compType()
                                .structType()
                                .fieldTypes();
                for (int i = 0; i < fields.length; i++)
                    visit(
                            roots,
                            pending,
                            fields[i].storageType().valType(),
                            entry.types,
                            object.field(i));
            } else if (entry.value instanceof WasmArray) {
                WasmArray object = (WasmArray) entry.value;
                ValType type =
                        entry.types
                                .getSubType(object.typeIdx())
                                .compType()
                                .arrayType()
                                .fieldType()
                                .storageType()
                                .valType();
                for (int i = 0; i < object.length(); i++)
                    visit(roots, pending, type, entry.types, object.get(i));
            } else if (entry.value instanceof WasmException) {
                WasmException exception = (WasmException) entry.value;
                int offset = 0;
                for (ValType type : exception.tag().type().params()) {
                    visit(roots, pending, type, entry.types, exception.args()[offset]);
                    offset += type.equals(ValType.V128) ? 2 : 1;
                }
            }
        }
    }

    private static void visit(
            Snapshot roots, ArrayDeque<Long> pending, ValType type, TypeSection types, long value) {
        if (type == null || !type.isReference() || value == Value.REF_NULL_VALUE) return;
        int heap = type.typeIdx();
        if (heap == ValType.TypeIdxCode.EXTERN.code()) {
            if (isGcRefId(value)) pending.add(value);
            else if (!Value.isI31(value)) roots.externals.add((int) value);
        } else if (heap == ValType.TypeIdxCode.FUNC.code()
                || heap >= 0 && types.getType(heap) != null) roots.functions.add((int) value);
        else pending.add(value);
    }

    public void safePoint() {
        safePoint(new long[0]);
    }

    public void safePoint(long[] results) {
        if (allocations >= SWEEP_INTERVAL) collect(results);
    }

    public void collect(long[] extra) {
        if (calls != 0) return;
        for (Entry entry : new ArrayList<>(arena.values())) entry.refresh();
        returned.clear();
        for (long address : extra) {
            Object value = find((int) address);
            if (value != null) returned.add(value);
        }
        arena.clear();
        transientRoots.clear();
        allocations = 0;
        drain();
    }

    public Snapshot retainedSnapshot() {
        Snapshot result = new Snapshot();
        for (Handle handle : handles.keySet()) if (!handle.closed) trace(result, handle.address());
        return result;
    }

    public Object root(Instance owner, ValType type, TypeSection types, long value) {
        if (value == Value.REF_NULL_VALUE || type == null || !type.isReference()) return null;
        int heap = type.typeIdx();
        if (heap == ValType.FuncRef.typeIdx()
                || heap == ValType.NoFuncRef.typeIdx()
                || heap >= 0 && types != null && types.getType(heap) != null)
            return owner == null ? functionRoot.apply(value) : owner.functionReference((int) value);
        if (Value.isI31(value)) return null;
        return value < -1 ? find((int) value) : externalRoot.apply(value);
    }

    public void capture(Instance owner, ValType type, TypeSection types, long value) {
        Object root = root(owner, type, types, value);
        if (root != null) transientRoots.add(root);
    }

    private Entry find(int address) {
        HeapReference value = values.get(address);
        return value == null ? null : value.get();
    }

    private void drain() {
        for (var value = queue.poll(); value != null; value = queue.poll()) {
            HeapReference ref = (HeapReference) value;
            if (values.remove(ref.address, ref)) bytes -= ref.bytes;
        }
    }

    public void clear() {
        for (Handle handle : new ArrayList<>(handles.keySet())) handle.close();
        values.clear();
        arena.clear();
        transientRoots.clear();
        returned.clear();
        instances.clear();
        bytes = 0;
        allocations = 0;
    }

    private final class HeapReference extends WeakReference<Entry> {
        final int address;
        final long bytes;

        HeapReference(Entry entry) {
            super(entry, queue);
            address = entry.address;
            bytes = entry.bytes;
        }
    }

    private final class Entry {
        final int address;
        final TypeSection types;
        final WasmGcRef value;
        final WeakReference<Instance> owner;
        final long bytes;
        Object[] roots;

        Entry(int address, TypeSection types, WasmGcRef value, Instance owner, long bytes) {
            this.address = address;
            this.types = types;
            this.value = value;
            this.owner = new WeakReference<>(owner);
            this.bytes = bytes;
        }

        void refresh() {
            if (value instanceof WasmStruct) {
                WasmStruct object = (WasmStruct) value;
                var fields =
                        types.getSubType(object.typeIdx()).compType().structType().fieldTypes();
                Object[] next = new Object[fields.length];
                for (int i = 0; i < fields.length; i++)
                    next[i] =
                            root(
                                    owner.get(),
                                    fields[i].storageType().valType(),
                                    types,
                                    object.field(i));
                roots = next;
            } else if (value instanceof WasmArray) {
                WasmArray object = (WasmArray) value;
                ValType element =
                        types.getSubType(object.typeIdx())
                                .compType()
                                .arrayType()
                                .fieldType()
                                .storageType()
                                .valType();
                Object[] next = new Object[object.length()];
                if (element != null && element.isReference())
                    for (int i = 0; i < next.length; i++)
                        next[i] = root(owner.get(), element, types, object.get(i));
                roots = next;
            } else if (value instanceof WasmException) {
                WasmException exception = (WasmException) value;
                Object[] next = new Object[exception.tag().type().params().size()];
                int offset = 0;
                for (int i = 0; i < next.length; i++) {
                    ValType type = exception.tag().type().params().get(i);
                    next[i] = root(owner.get(), type, types, exception.args()[offset]);
                    offset += type.equals(ValType.V128) ? 2 : 1;
                }
                roots = next;
            }
        }
    }
}
