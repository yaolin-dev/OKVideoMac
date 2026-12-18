package com.dylibso.chicory.runtime;

import static com.dylibso.chicory.runtime.ConstantEvaluators.computeConstantInstance;
import static com.dylibso.chicory.runtime.ConstantEvaluators.computeConstantValue;
import static com.dylibso.chicory.wasm.types.ExternalType.FUNCTION;
import static com.dylibso.chicory.wasm.types.ExternalType.GLOBAL;
import static com.dylibso.chicory.wasm.types.ExternalType.MEMORY;
import static com.dylibso.chicory.wasm.types.ExternalType.TABLE;
import static com.dylibso.chicory.wasm.types.ExternalType.TAG;

import static java.util.Objects.requireNonNullElse;
import static java.util.Objects.requireNonNullElseGet;

import com.dylibso.chicory.runtime.internal.GcRefStore;
import com.dylibso.chicory.wasm.InvalidException;
import com.dylibso.chicory.wasm.UninstantiableException;
import com.dylibso.chicory.wasm.UnlinkableException;
import com.dylibso.chicory.wasm.WasmModule;
import com.dylibso.chicory.wasm.types.ActiveDataSegment;
import com.dylibso.chicory.wasm.types.ActiveElement;
import com.dylibso.chicory.wasm.types.DataSegment;
import com.dylibso.chicory.wasm.types.Element;
import com.dylibso.chicory.wasm.types.Export;
import com.dylibso.chicory.wasm.types.ExportSection;
import com.dylibso.chicory.wasm.types.ExternalType;
import com.dylibso.chicory.wasm.types.FunctionBody;
import com.dylibso.chicory.wasm.types.FunctionImport;
import com.dylibso.chicory.wasm.types.FunctionType;
import com.dylibso.chicory.wasm.types.Global;
import com.dylibso.chicory.wasm.types.GlobalImport;
import com.dylibso.chicory.wasm.types.Import;
import com.dylibso.chicory.wasm.types.Instruction;
import com.dylibso.chicory.wasm.types.MemoryImport;
import com.dylibso.chicory.wasm.types.MemoryLimits;
import com.dylibso.chicory.wasm.types.MemorySection;
import com.dylibso.chicory.wasm.types.MutabilityType;
import com.dylibso.chicory.wasm.types.PassiveDataSegment;
import com.dylibso.chicory.wasm.types.Table;
import com.dylibso.chicory.wasm.types.TableImport;
import com.dylibso.chicory.wasm.types.TagImport;
import com.dylibso.chicory.wasm.types.TagSection;
import com.dylibso.chicory.wasm.types.TagType;
import com.dylibso.chicory.wasm.types.TypeSection;
import com.dylibso.chicory.wasm.types.ValType;
import com.dylibso.chicory.wasm.types.Value;

import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.Function;
import java.util.stream.Collectors;

public class Instance {
    public static final String START_FUNCTION_NAME = "_start";

    private final WasmModule module;
    private final Machine machine;
    private final FunctionBody[] functions;
    private final GlobalFactory globalFactory;
    private final Memory[] memories;
    private final DataSegment[] dataSegments;
    private final Global[] globalInitializers;
    private final GlobalInstance[] globals;
    private final FunctionType[] types;
    private final int[] functionTypes;
    private final ImportValues imports;
    private final TableInstance[] tables;
    private final Element[] elements;
    private final TagInstance[] tags;
    private final Map<String, Export> exports;
    private final ExecutionListener listener;
    private final Exports fluentExports;

    private final GcRefStore gcRefs;
    private final java.util.function.LongUnaryOperator internalize;
    private final FunctionReferenceStore functionReferences;

    Instance(
            WasmModule module,
            Global[] globalInitializers,
            Memory[] memories,
            DataSegment[] dataSegments,
            FunctionBody[] functions,
            FunctionType[] types,
            int[] functionTypes,
            ImportValues imports,
            Table[] tables,
            Element[] elements,
            TagType[] tags,
            Map<String, Export> exports,
            Function<Instance, Machine> machineFactory,
            TableFactory tableFactory,
            GlobalFactory globalFactory,
            boolean initialize,
            boolean start,
            ExecutionListener listener,
            FunctionReferenceStore functionReferences,
            GcRefStore gcReferences,
            java.util.function.LongUnaryOperator internalize) {
        this.module = module;
        this.functionReferences = functionReferences;
        this.globalInitializers = globalInitializers.clone();
        this.globals = new GlobalInstance[globalInitializers.length];
        this.memories = memories;
        this.dataSegments = dataSegments;
        this.functions = functions.clone();
        this.types = types.clone();
        this.functionTypes = functionTypes.clone();
        this.imports = imports;
        this.machine = machineFactory.apply(this);
        this.tables = new TableInstance[tables.length];
        this.elements = elements.clone();
        this.tags = (tags == null) ? new TagInstance[0] : new TagInstance[tags.length];
        for (int i = 0; i < this.tags.length; i++) {
            this.tags[i] = new TagInstance(tags[i]);
            this.tags[i].setType(types[tags[i].typeIdx()]);
            this.tags[i].typeContext(module.typeSection());
        }
        this.exports = exports;
        this.listener = listener;
        this.globalFactory = globalFactory;
        this.fluentExports = new Exports(this);

        this.gcRefs = gcReferences;
        this.internalize = internalize;
        gcRefs.attach(this);

        for (int i = 0; i < tables.length; i++) {
            long rawValue = computeConstantValue(this, tables[i].initialize())[0];
            var initValue = OpcodeImpl.boxForTable(rawValue, this);
            if (tableFactory != null) {
                this.tables[i] = tableFactory.create(tables[i], initValue);
            } else {
                this.tables[i] = new TableInstance(tables[i], initValue);
            }
            this.tables[i].typeContext(module.typeSection());
            this.tables[i].bindReferences(gcRefs);
            if (initValue != Value.REF_NULL_VALUE && this.tables[i].holdsFunctions()) {
                Instance owner = computeConstantInstance(this, tables[i].initialize());
                for (int slot = 0; slot < this.tables[i].size(); slot++) {
                    this.tables[i].setRef(slot, initValue, owner);
                }
            }
        }

        if (initialize) {
            initialize(start);
        }
    }

    public Instance initialize(boolean start) {
        // Globals must be initialized before element/data segments,
        // because segment offsets can reference local globals via global.get.
        for (var i = 0; i < globalInitializers.length; i++) {
            var g = globalInitializers[i];
            var values = computeConstantValue(this, g.initInstructions());
            if (globalFactory != null) {
                globals[i] =
                        globalFactory.create(
                                values[0],
                                (values.length > 1) ? values[1] : 0,
                                g.valueType(),
                                g.mutabilityType());
            } else {
                globals[i] =
                        new GlobalInstance(
                                values[0],
                                (values.length > 1) ? values[1] : 0,
                                g.valueType(),
                                g.mutabilityType());
            }
            globals[i].typeContext(module.typeSection());
            globals[i].bindReferences(gcRefs);
            if (g.valueType().isReference() && !g.valueType().equals(ValType.ExternRef)) {
                globals[i].setInstance(this);
            }
        }

        for (var el : elements) {
            if (el instanceof ActiveElement) {
                var ae = (ActiveElement) el;
                var table = table(ae.tableIndex());
                int offset = (int) computeConstantValue(this, ae.offset())[0];

                List<List<Instruction>> initializers = ae.initializers();
                if (offset > table.limits().min()
                        || (offset + initializers.size() - 1) >= table.size()) {
                    throw new UninstantiableException("out of bounds table access");
                }
                for (int i = 0; i < initializers.size(); i++) {
                    final List<Instruction> init = initializers.get(i);
                    int index = offset + i;
                    var value = computeConstantValue(this, init);
                    var inst = computeConstantInstance(this, init);

                    assert ae.type().isReference();
                    table.setRef(index, OpcodeImpl.boxForTable(value[0], this), inst);
                }
            }
        }

        int importedMemCount = imports.memoryCount();
        int definedMemCount = memories.length;
        int totalMemCount = importedMemCount + definedMemCount;

        if (totalMemCount > 0) {
            for (int i = 0; i < definedMemCount; i++) {
                memories[i].zero();
                memories[i].initialize(this, dataSegments, importedMemCount + i);
            }
            for (int i = 0; i < importedMemCount; i++) {
                imports.memory(i).memory().initialize(this, dataSegments, i);
            }
        } else if (Arrays.stream(dataSegments).anyMatch(ds -> ds instanceof ActiveDataSegment)) {
            for (var ds : dataSegments) {
                if (ds instanceof ActiveDataSegment) {
                    var seg = (ActiveDataSegment) ds;
                    throw new InvalidException("unknown memory " + seg.index());
                }
            }
            throw new InvalidException("unknown memory");
        }

        for (int i = 0; i < dataSegments.length; i++) {
            if (dataSegments[i] instanceof ActiveDataSegment) {
                dropDataSegment(i);
            }
        }

        if (this.module.startSection().isPresent()) {
            try {
                this.machine.call(
                        (int) this.module.startSection().get().startIndex(), new long[] {});
            } catch (TrapException e) {
                throw new UninstantiableException(e.getMessage(), e);
            }
        }

        Export startFunction = this.exports.get(START_FUNCTION_NAME);
        if (startFunction != null && start) {
            try {
                export(START_FUNCTION_NAME).apply();
            } catch (ExecutionCompletedException e) {
                // return
            }
        }

        // Safe point: wasm stack is empty after init
        gcSafePoint();

        return this;
    }

    public FunctionType exportType(String name) {
        return type(functionType(exports.get(name).index()));
    }

    public static final class Exports {
        private final Instance instance;

        private Exports(Instance instance) {
            this.instance = instance;
        }

        private Export getExport(ExternalType type, String name) throws InvalidException {
            var export = instance.exports.get(name);
            if (export == null) {
                throw new InvalidException("Unknown export with name " + name);
            } else if (export.exportType() != type) {
                throw new InvalidException(
                        "The export "
                                + export.name()
                                + " is of type "
                                + export.exportType()
                                + " and cannot be converted to "
                                + type);
            }
            return export;
        }

        public ExportFunction function(String name) {
            var export = getExport(FUNCTION, name);
            return args -> {
                long[] results = null;
                try {
                    results = instance.machine.call(export.index(), args);
                    return results;
                } finally {
                    var roots = new java.util.ArrayList<Long>();
                    if (results != null) {
                        int offset = 0;
                        for (ValType type :
                                instance.type(instance.functionType(export.index())).returns()) {
                            if (GcRefStore.isGcRefId(results[offset])
                                    && (GcRefStore.isGcType(type, instance.module().typeSection())
                                            || type.typeIdx() == ValType.ExternRef.typeIdx()
                                            || type.typeIdx() == ValType.ExnRef.typeIdx()))
                                roots.add(results[offset]);
                            offset += type.equals(ValType.V128) ? 2 : 1;
                        }
                    }
                    instance.gcRefs.safePoint(roots.stream().mapToLong(Long::longValue).toArray());
                }
            };
        }

        public GlobalInstance global(String name) {
            var export = getExport(GLOBAL, name);
            return instance.global(export.index());
        }

        public TableInstance table(String name) {
            var export = getExport(TABLE, name);
            return instance.table(export.index());
        }

        public Memory memory(String name) {
            var export = getExport(MEMORY, name);
            return instance.memory(export.index());
        }
    }

    public Exports exports() {
        return fluentExports;
    }

    public ExportFunction export(String name) {
        return this.fluentExports.function(name);
    }

    public FunctionBody function(long idx) {
        if (idx < 0 || idx >= (functions.length + imports.functionCount())) {
            throw new InvalidException("unknown function " + idx);
        } else if (idx < imports.functionCount()) {
            return null;
        }
        return functions[(int) idx - imports.functionCount()];
    }

    public int functionCount() {
        return imports.functionCount() + functions.length;
    }

    public int globalCount() {
        return imports.globalCount() + globals.length;
    }

    public int tableCount() {
        return imports.tableCount() + tables.length;
    }

    public Memory memory() {
        if (imports.memoryCount() > 0) {
            return imports.memory(0).memory();
        }
        if (memories.length > 0) {
            return memories[0];
        }
        return null;
    }

    public int memoryCount() {
        return memories.length + imports.memoryCount();
    }

    public Memory memory(int index) {
        int totalMemories = memories.length + imports.memoryCount();
        if (index < 0 || index >= totalMemories) {
            throw new InvalidException("unknown memory " + index);
        }
        if (index < imports.memoryCount()) {
            return imports.memory(index).memory();
        }
        return memories[index - imports.memoryCount()];
    }

    public FunctionReferenceStore functionReferences() {
        return functionReferences;
    }

    public boolean acceptsFunctionReference(long value, ValType type) {
        return functionReferences.accepts(value, type, module.typeSection());
    }

    public int referenceFunction(int index) {
        return functionReferences.register(this, index);
    }

    public FunctionReference functionReference(int index) {
        if (index < -1) {
            return functionReferences.get(index);
        }
        Instance owner = this;
        for (; ; ) {
            if (index < 0 || index >= owner.functionCount()) {
                throw new InvalidException("unknown function " + index);
            }
            if (index >= owner.imports.functionCount()) {
                return new FunctionReference(owner, index);
            }
            ImportFunction function = owner.imports.function(index);
            if (function.sourceFunctionIndex() < 0) {
                return new FunctionReference(owner, index);
            }
            index = function.sourceFunctionIndex();
            owner = function.sourceInstance();
        }
    }

    public byte[] dataSegmentData(int idx) {
        return dataSegments[idx].data();
    }

    public void dropDataSegment(int idx) {
        dataSegments[idx] = PassiveDataSegment.EMPTY;
    }

    public GlobalInstance global(int idx) {
        if (idx < imports.globalCount()) {
            return imports.global(idx).instance();
        }
        var i = idx - imports.globalCount();
        if (i < 0 || i >= globals.length) {
            throw new InvalidException("unknown global " + idx);
        }
        return globals[idx - imports.globalCount()];
    }

    public FunctionType type(int idx) {
        if (idx >= types.length) {
            throw new InvalidException("unknown type " + idx);
        }
        return types[idx];
    }

    public int functionType(int idx) {
        if (idx >= functionTypes.length) {
            throw new InvalidException("unknown function " + idx);
        }
        return functionTypes[idx];
    }

    public ImportValues imports() {
        return imports;
    }

    public WasmModule module() {
        return module;
    }

    public TableInstance table(int idx) {
        if (idx < 0 || idx >= (tables.length + imports.tableCount())) {
            throw new InvalidException("unknown table " + idx);
        }
        if (idx < imports.tableCount()) {
            return imports.table(idx).table();
        }
        return tables[idx - imports.tableCount()];
    }

    public Element element(int idx) {
        if (idx < 0 || idx >= elements.length) {
            throw new InvalidException("unknown elem segment " + idx);
        }
        return elements[idx];
    }

    public int elementCount() {
        return elements.length;
    }

    public void setElement(int idx, Element val) {
        elements[idx] = val;
    }

    public TagInstance tag(int idx) {
        if (idx < imports.tagCount()) {
            return imports.tag(idx).tag();
        }
        return tags[idx - imports.tagCount()];
    }

    public int tagCount() {
        return tags.length;
    }

    public int registerException(WasmException ex) {
        return ex.address(gcRefs);
    }

    public WasmException exn(int idx) {
        Object value = gcRefs.get(idx);
        if (!(value instanceof WasmException)) throw new TrapException("null exception reference");
        return (WasmException) value;
    }

    public long[] array(int idx) {
        var gcRef = gcRefs.get(idx);
        if (gcRef instanceof WasmArray) {
            return ((WasmArray) gcRef).elements();
        }
        return null;
    }

    public long internalize(long external) {
        long value = internalize.applyAsLong(external);
        if (GcRefStore.isGcRefId(value)) {
            WasmGcRef reference = gcRefs.get((int) value);
            if (reference instanceof WasmI31Ref) {
                return Value.encodeI31(((WasmI31Ref) reference).value());
            }
        }
        return value;
    }

    public GcRefStore gcReferences() {
        return gcRefs;
    }

    public void checkGcAllocation(int length) {
        gcRefs.checkAllocation(length);
    }

    public int registerGcRef(WasmGcRef ref) {
        return gcRefs.put(this, ref);
    }

    public WasmGcRef gcRef(int idx) {
        return gcRefs.get(idx);
    }

    public boolean heapTypeMatch(
            long ref, boolean nullable, int targetHeapType, int sourceHeapType) {
        if (ref == Value.REF_NULL_VALUE) {
            return nullable;
        }
        // Bottom types never match non-null values
        if (targetHeapType == ValType.TypeIdxCode.NONE.code()
                || targetHeapType == ValType.TypeIdxCode.NOFUNC.code()
                || targetHeapType == ValType.TypeIdxCode.NOEXTERN.code()) {
            return false;
        }
        // For abstract func/extern targets: the validator guarantees the operand
        // is in the correct hierarchy, so any non-null value matches.
        if (targetHeapType == ValType.TypeIdxCode.FUNC.code()
                || targetHeapType == ValType.TypeIdxCode.EXTERN.code()) {
            return true;
        }
        // Dispatch based on source hierarchy
        if (sourceHeapType == ValType.TypeIdxCode.FUNC.code()) {
            return functionReferences.matches(ref, module.typeSection(), targetHeapType);
        }
        // ANY hierarchy: i31, struct, array, or internalized externref
        if (Value.isI31(ref)) {
            return heapTypeSubOf(ValType.TypeIdxCode.I31.code(), targetHeapType);
        }
        var gc = gcRef((int) ref);
        if (gc != null) {
            return gcRefs.matches((int) ref, module.typeSection(), targetHeapType);
        }
        // Internalized externref (via any.convert_extern)
        return targetHeapType == ValType.TypeIdxCode.ANY.code();
    }

    private boolean heapTypeSubOf(int actual, int target) {
        if (actual == target) {
            return true;
        }
        return ValType.heapTypeSubtype(actual, target, module.typeSection());
    }

    /** Epoch-based GC safe point. Call when the wasm stack is guaranteed empty. */
    void gcSafePoint() {
        gcRefs.safePoint();
    }

    public Machine getMachine() {
        return machine;
    }

    void onExecution(Instruction instruction, MStack stack) {
        if (listener != null) {
            listener.onExecution(instruction, stack);
        }
    }

    public static Builder builder(WasmModule module) {
        return new Builder(module);
    }

    public static final class Builder {
        private final WasmModule module;

        private boolean initialize = true;
        private boolean start = true;
        private MemoryLimits memoryLimits;
        private Function<MemoryLimits, Memory> memoryFactory;
        private TableFactory tableFactory;
        private GlobalFactory globalFactory;
        private ExecutionListener listener;
        private ImportValues importValues;
        private List<ImportValue> indexedImports;
        private Function<Instance, Machine> machineFactory;
        private FunctionReferenceStore functionReferences = new FunctionReferenceStore();
        private GcRefStore gcReferences = new GcRefStore();
        private java.util.function.LongUnaryOperator internalize = value -> value;

        private Builder(WasmModule module) {
            this.module = Objects.requireNonNull(module);
        }

        public Builder withInitialize(boolean init) {
            this.initialize = init;
            return this;
        }

        public Builder withStart(boolean s) {
            this.start = s;
            return this;
        }

        public Builder withMemoryLimits(MemoryLimits limits) {
            this.memoryLimits = limits;
            return this;
        }

        public Builder withMemoryFactory(Function<MemoryLimits, Memory> memoryFactory) {
            this.memoryFactory = memoryFactory;
            return this;
        }

        public Builder withTableFactory(TableFactory tableFactory) {
            this.tableFactory = tableFactory;
            return this;
        }

        public Builder withGlobalFactory(GlobalFactory globalFactory) {
            this.globalFactory = globalFactory;
            return this;
        }

        /*
         * This method is experimental and might be dropped without notice in future releases.
         */
        public Builder withUnsafeExecutionListener(ExecutionListener listener) {
            this.listener = listener;
            return this;
        }

        public Builder withImportValuesByIndex(List<ImportValue> imports) {
            this.indexedImports = List.copyOf(imports);
            return this;
        }

        public Builder withImportValues(ImportValues importValues) {
            this.indexedImports = null;
            this.importValues = importValues;
            return this;
        }

        public Builder withReferenceInternalizer(java.util.function.LongUnaryOperator internalize) {
            this.internalize = Objects.requireNonNull(internalize);
            return this;
        }

        public Builder withGcRefStore(GcRefStore store) {
            this.gcReferences = Objects.requireNonNull(store);
            return this;
        }

        public Builder withFunctionReferenceStore(FunctionReferenceStore store) {
            this.functionReferences = Objects.requireNonNull(store);
            return this;
        }

        public Builder withMachineFactory(Function<Instance, Machine> machineFactory) {
            this.machineFactory = machineFactory;
            return this;
        }

        private boolean checkExternalFunctionSignature(FunctionImport imprt, ImportFunction f) {
            try {
                validateExternalFunctionSignature(imprt, f);
                return true;
            } catch (UnlinkableException e) {
                return false;
            }
        }

        private void validateExternalFunctionSignature(FunctionImport imprt, ImportFunction f) {
            // Use cross-module canonical type matching when source instance is available
            if (f.sourceInstance() != null) {
                Instance src = f.sourceInstance();
                if (f.sourceFunctionIndex() >= 0) {
                    if (!crossModuleTypeSubtype(
                            src.module().typeSection(),
                            src.functionType(f.sourceFunctionIndex()),
                            module.typeSection(),
                            imprt.typeIndex())) {
                        throw new UnlinkableException(
                                "incompatible import type for host function "
                                        + f.module()
                                        + "."
                                        + f.name());
                    }
                    return;
                }
                ExportSection srcExports = src.module().exportSection();
                for (int i = 0; i < srcExports.exportCount(); i++) {
                    Export e = srcExports.getExport(i);
                    if (e.name().equals(f.name()) && e.exportType() == ExternalType.FUNCTION) {
                        int typeIdx = src.functionType(e.index());
                        if (!crossModuleTypeSubtype(
                                src.module().typeSection(),
                                typeIdx,
                                module.typeSection(),
                                imprt.typeIndex())) {
                            throw new UnlinkableException(
                                    "incompatible import type for host function "
                                            + f.module()
                                            + "."
                                            + f.name());
                        }
                        return;
                    }
                }
            }
            // Fallback: structural comparison for host-provided functions
            var expectedType = module.typeSection().getType(imprt.typeIndex());

            if (!f.functionType().equals(expectedType)) {
                throw new UnlinkableException(
                        "incompatible import type for host function "
                                + f.module()
                                + "."
                                + f.name());
            }
        }

        /**
         * Check if exportTypeIdx from exportTs is a subtype of importTypeIdx from importTs.
         * Walks up the export type's declared supertype chain checking canonical equivalence.
         */
        private static boolean crossModuleTypeSubtype(
                TypeSection exportTs, int exportTypeIdx, TypeSection importTs, int importTypeIdx) {
            // Walk up the supertype chain of the export type
            int currentIdx = exportTypeIdx;
            while (currentIdx >= 0) {
                if (TypeSection.crossModuleCanonicallyEquivalent(
                        exportTs, currentIdx, importTs, importTypeIdx)) {
                    return true;
                }
                // Move to parent type
                var subType = exportTs.getSubType(currentIdx);
                int[] supers = subType.typeIdx();
                if (supers.length == 0) {
                    break;
                }
                currentIdx = supers[0];
            }
            return false;
        }

        private static boolean crossModuleValueType(
                ValType actual,
                TypeSection source,
                ValType expected,
                TypeSection target,
                boolean exact) {
            if (!actual.isReference() || !expected.isReference()) return actual.equals(expected);
            if (exact
                    ? actual.isNullable() != expected.isNullable()
                    : actual.isNullable() && !expected.isNullable()) return false;
            int a = actual.typeIdx(), b = expected.typeIdx();
            if (a >= 0 && b >= 0) {
                return source != null
                        && target != null
                        && (exact
                                ? TypeSection.crossModuleCanonicallyEquivalent(source, a, target, b)
                                : crossModuleTypeSubtype(source, a, target, b));
            }
            if (exact) return a == b;
            return ValType.heapTypeSubtype(a, b, a >= 0 ? source : target);
        }

        private boolean checkHostGlobalType(GlobalImport i, ImportGlobal g) {
            try {
                validateHostGlobalType(i, g);
                return true;
            } catch (UnlinkableException e) {
                return false;
            }
        }

        private void validateHostGlobalType(GlobalImport i, ImportGlobal g) {
            boolean typesMatch =
                    crossModuleValueType(
                            g.instance().getType(),
                            g.instance().typeContext(),
                            i.type(),
                            module.typeSection(),
                            i.mutabilityType() == MutabilityType.Var);

            if (!typesMatch || i.mutabilityType() != g.instance().getMutabilityType()) {
                throw new UnlinkableException("incompatible import type");
            }
        }

        private boolean checkHostTagType(TagImport i, ImportTag t) {
            try {
                validateHostTagType(i, t);
                return true;
            } catch (UnlinkableException e) {
                return false;
            }
        }

        private void validateHostTagType(TagImport i, ImportTag t) {
            var expectedType = module.typeSection().getType(i.tagType().typeIdx());
            var gotType = t.tag().type();
            if (expectedType.params().size() != gotType.params().size()
                    || expectedType.returns().size() != gotType.returns().size()) {
                throw new UnlinkableException(
                        "incompatible import type for tag " + t.module() + "." + t.name());
            }
            for (int j = 0; j < expectedType.params().size(); j++) {
                var expected = expectedType.params().get(j);
                var got = gotType.params().get(j);
                if (!crossModuleValueType(
                        got, t.tag().typeContext(), expected, module.typeSection(), true)) {
                    throw new UnlinkableException(
                            "incompatible import type for tag " + t.module() + "." + t.name());
                }
            }
            for (int j = 0; j < expectedType.returns().size(); j++) {
                var expected = expectedType.returns().get(j);
                var got = gotType.returns().get(j);
                if (!crossModuleValueType(
                        got, t.tag().typeContext(), expected, module.typeSection(), true)) {
                    throw new UnlinkableException(
                            "incompatible import type for tag " + t.module() + "." + t.name());
                }
            }
        }

        private boolean checkHostTableType(TableImport i, ImportTable t) {
            try {
                validateHostTableType(i, t);
                return true;
            } catch (UnlinkableException e) {
                return false;
            }
        }

        private void validateHostTableType(TableImport i, ImportTable t) {
            var minExpected = t.table().limits().min();
            var maxExpected = t.table().limits().max();
            var minCurrent = i.limits().min();
            var maxCurrent = i.limits().max();
            if (!crossModuleValueType(
                    t.table().elementType(),
                    t.table().typeContext(),
                    i.entryType(),
                    module.typeSection(),
                    true)) {
                throw new UnlinkableException("incompatible import type");
            } else if (minExpected < minCurrent
                    || maxExpected > maxCurrent
                    || t.table().limits().shared() != i.limits().shared()) {
                throw new UnlinkableException(
                        "incompatible import type, non-compatible limits, expected: "
                                + i.limits()
                                + ", current: "
                                + t.table().limits()
                                + " on table: "
                                + t.module()
                                + "."
                                + t.name());
            }
        }

        private void validateHostMemoryType(MemoryImport i, ImportMemory m) {
            // Notice we do not compare to m.memory().initialPages()
            // because m might have grown in the meantime.
            // Instead, we use the current number of pages.
            var hostMemCurrentPages = m.memory().pages();
            var hostMemMaxPages = m.memory().maximumPages();
            var importInitialPages = i.limits().initialPages();
            var importMaxPages = i.limits().maximumPages();

            // HostMem bounds [x,y] must be within the import bounds [a, b]; i.e., a <= x, y >= b.
            // In other words, the bounds are not valid when:
            // - HostMem current number of pages cannot be less than the import lower bound.
            // - HostMem upper bound cannot be larger than the given upper bound.
            if (hostMemCurrentPages < importInitialPages
                    || hostMemMaxPages > importMaxPages
                    || m.memory().shared() != i.limits().shared()) {
                throw new UnlinkableException(
                        "incompatible import type, non-compatible limits, import: "
                                + i.limits()
                                + ", host initial pages: "
                                + m.memory().initialPages()
                                + ", host max pages: "
                                + m.memory().maximumPages()
                                + ", host shared: "
                                + m.memory().shared()
                                + " on memory: "
                                + m.module()
                                + "."
                                + m.name());
            }
        }

        private void validateNegativeImportType(
                String moduleName, String name, ImportValue[] external) {
            for (var fh : external) {
                if (fh.module().equals(moduleName) && fh.name().equals(name)) {
                    throw new UnlinkableException("incompatible import type");
                }
            }
        }

        private void validateNegativeImportType(
                String moduleName, String name, ExternalType typ, ImportValues importValues) {
            switch (typ) {
                case FUNCTION:
                    validateNegativeImportType(moduleName, name, importValues.globals());
                    validateNegativeImportType(moduleName, name, importValues.memories());
                    validateNegativeImportType(moduleName, name, importValues.tables());
                    validateNegativeImportType(moduleName, name, importValues.tags());
                    break;
                case GLOBAL:
                    validateNegativeImportType(moduleName, name, importValues.functions());
                    validateNegativeImportType(moduleName, name, importValues.memories());
                    validateNegativeImportType(moduleName, name, importValues.tables());
                    validateNegativeImportType(moduleName, name, importValues.tags());
                    break;
                case MEMORY:
                    validateNegativeImportType(moduleName, name, importValues.functions());
                    validateNegativeImportType(moduleName, name, importValues.globals());
                    validateNegativeImportType(moduleName, name, importValues.tables());
                    validateNegativeImportType(moduleName, name, importValues.tags());
                    break;
                case TABLE:
                    validateNegativeImportType(moduleName, name, importValues.functions());
                    validateNegativeImportType(moduleName, name, importValues.globals());
                    validateNegativeImportType(moduleName, name, importValues.memories());
                    validateNegativeImportType(moduleName, name, importValues.tags());
                    break;
                case TAG:
                    validateNegativeImportType(moduleName, name, importValues.functions());
                    validateNegativeImportType(moduleName, name, importValues.globals());
                    validateNegativeImportType(moduleName, name, importValues.memories());
                    validateNegativeImportType(moduleName, name, importValues.tables());
                    break;
            }
        }

        private ImportValues mapIndexedImports(Import[] imports, List<ImportValue> values) {
            if (imports.length != values.size()) {
                throw new UnlinkableException("import count mismatch");
            }
            ImportValues.Builder result = ImportValues.builder();
            for (int index = 0; index < imports.length; index++) {
                ImportValue value = values.get(index);
                ImportValues.Builder single = ImportValues.builder();
                if (value instanceof ImportFunction) {
                    single.addFunction((ImportFunction) value);
                } else if (value instanceof ImportGlobal) {
                    single.addGlobal((ImportGlobal) value);
                } else if (value instanceof ImportMemory) {
                    single.addMemory((ImportMemory) value);
                } else if (value instanceof ImportTable) {
                    single.addTable((ImportTable) value);
                } else if (value instanceof ImportTag) {
                    single.addTag((ImportTag) value);
                } else {
                    throw new UnlinkableException("unsupported import value");
                }
                ImportValues mapped = mapHostImports(new Import[] {imports[index]}, single.build());
                result.addFunction(mapped.functions());
                result.addGlobal(mapped.globals());
                result.addMemory(mapped.memories());
                result.addTable(mapped.tables());
                result.addTag(mapped.tags());
            }
            return result.build();
        }

        private ImportValues mapHostImports(Import[] imports, ImportValues importValues) {
            Function<ExternalType, Integer> count =
                    t -> (int) Arrays.stream(imports).filter(i -> i.importType() == t).count();

            // TODO: this can probably be refactored ...
            var hostFuncs = new ImportFunction[count.apply(FUNCTION)];
            var hostFuncIdx = 0;
            var hostGlobals = new ImportGlobal[count.apply(GLOBAL)];
            var hostGlobalIdx = 0;
            var hostMems = new ImportMemory[count.apply(MEMORY)];
            var hostMemIdx = 0;
            var hostTags = new ImportTag[count.apply(TAG)];
            var hostTagIdx = 0;
            var hostTables = new ImportTable[count.apply(TABLE)];
            var hostTableIdx = 0;
            int cnt;
            var names =
                    Arrays.stream(imports)
                            .map(i -> i.module() + "." + i.name())
                            .collect(Collectors.toList());
            for (var impIdx = 0; impIdx < imports.length; impIdx++) {
                var i = imports[impIdx];
                var name = i.module() + "." + i.name();
                var aliases = names.stream().filter(s -> s.equals(name));
                var aliasesCount = aliases.count();
                var aliasNum = 0;
                var found = false;
                validateNegativeImportType(i.module(), i.name(), i.importType(), importValues);
                Function<ImportValue, Boolean> checkName =
                        (ImportValue fh) ->
                                i.module().equals(fh.module()) && i.name().equals(fh.name());
                switch (i.importType()) {
                    case FUNCTION:
                        cnt = importValues.functionCount();
                        for (int j = 0; j < cnt; j++) {
                            ImportFunction f = importValues.function(j);
                            if (checkName.apply(f)) {
                                if (aliasesCount == 1 || ++aliasNum == aliasesCount) {
                                    validateExternalFunctionSignature((FunctionImport) i, f);
                                } else if (!checkExternalFunctionSignature((FunctionImport) i, f)) {
                                    continue;
                                }
                                hostFuncs[hostFuncIdx] = f;
                                found = true;
                                break;
                            }
                        }
                        hostFuncIdx++;
                        break;
                    case GLOBAL:
                        cnt = importValues.globalCount();
                        for (int j = 0; j < cnt; j++) {
                            ImportGlobal g = importValues.global(j);
                            if (checkName.apply(g)) {
                                if (aliasesCount == 1 || ++aliasNum == aliasesCount) {
                                    validateHostGlobalType((GlobalImport) i, g);
                                } else if (!checkHostGlobalType((GlobalImport) i, g)) {
                                    continue;
                                }
                                hostGlobals[hostGlobalIdx] = g;
                                found = true;
                                break;
                            }
                        }
                        hostGlobalIdx++;
                        break;
                    case MEMORY:
                        cnt = importValues.memoryCount();
                        for (int j = 0; j < cnt; j++) {
                            ImportMemory m = importValues.memory(j);
                            if (checkName.apply(m)) {
                                validateHostMemoryType((MemoryImport) i, m);
                                hostMems[hostMemIdx] = m;
                                found = true;
                                break;
                            }
                        }
                        hostMemIdx++;
                        break;
                    case TABLE:
                        cnt = importValues.tableCount();
                        for (int j = 0; j < cnt; j++) {
                            ImportTable t = importValues.table(j);
                            if (checkName.apply(t)) {
                                if (aliasesCount == 1 || ++aliasNum == aliasesCount) {
                                    validateHostTableType((TableImport) i, t);
                                } else if (!checkHostTableType((TableImport) i, t)) {
                                    continue;
                                }
                                hostTables[hostTableIdx] = t;
                                found = true;
                                break;
                            }
                        }
                        hostTableIdx++;
                        break;
                    case TAG:
                        cnt = importValues.tagCount();
                        for (int j = 0; j < cnt; j++) {
                            ImportTag t = importValues.tag(j);
                            if (checkName.apply(t)) {
                                if (aliasesCount == 1 || ++aliasNum == aliasesCount) {
                                    validateHostTagType((TagImport) i, t);
                                } else if (!checkHostTagType((TagImport) i, t)) {
                                    continue;
                                }
                                hostTags[hostTagIdx] = t;
                                found = true;
                                break;
                            }
                        }
                        hostTagIdx++;
                        break;
                }
                if (!found) {
                    throw new UnlinkableException(
                            "unknown import, could not find host function for import number: "
                                    + impIdx
                                    + " named "
                                    + name);
                }
            }

            return ImportValues.builder()
                    .addFunction(hostFuncs)
                    .addGlobal(hostGlobals)
                    .addMemory(hostMems)
                    .addTable(hostTables)
                    .addTag(hostTags)
                    .build();
        }

        private Map<String, Export> genExports(ExportSection export) {
            var exports = new HashMap<String, Export>();
            int cnt = export.exportCount();
            for (int i = 0; i < cnt; i++) {
                Export e = export.getExport(i);
                if (exports.containsKey(e.name())) {
                    throw new InvalidException("duplicate export name " + e.name());
                }
                exports.put(e.name(), e);
            }
            return exports;
        }

        public Instance build() {
            Map<String, Export> exports = genExports(module.exportSection());
            var globalInitializers = module.globalSection().globals();

            var dataSegments = module.dataSection().dataSegments();
            var types = module.typeSection().types();
            int numFuncTypes =
                    module.functionSection().functionCount()
                            + module.importSection().count(FUNCTION);

            FunctionBody[] functions = module.codeSection().functionBodies();

            int importId = 0;
            var functionTypes = new int[numFuncTypes];
            var funcIdx = 0;

            int importCount = module.importSection().importCount();
            var imports = new Import[importCount];
            for (int i = 0; i < importCount; i++) {
                Import imprt = module.importSection().getImport(i);
                if (imprt.importType() == FUNCTION) {
                    var type = ((FunctionImport) imprt).typeIndex();
                    if (type >= this.module.typeSection().subTypeCount()) {
                        throw new InvalidException("unknown type");
                    }
                    functionTypes[funcIdx] = type;
                    funcIdx++;
                }
                imports[importId++] = imprt;
            }

            var mappedHostImports =
                    indexedImports != null
                            ? mapIndexedImports(imports, indexedImports)
                            : mapHostImports(
                                    imports,
                                    requireNonNullElseGet(importValues, ImportValues::empty));

            for (int i = 0; i < module.functionSection().functionCount(); i++) {
                functionTypes[funcIdx++] = module.functionSection().getFunctionType(i);
            }

            var tableLength = module.tableSection().tableCount();
            Table[] tables = new Table[tableLength];
            for (int i = 0; i < tableLength; i++) {
                tables[i] = module.tableSection().getTable(i);
            }

            Element[] elements = module.elementSection().elements();

            Memory[] memories = new Memory[0];
            if (module.memorySection().isPresent()) {
                var memSection = module.memorySection().get();
                memories = new Memory[memSection.memoryCount()];
                for (int i = 0; i < memSection.memoryCount(); i++) {
                    var limits = memSection.getMemory(i).limits();
                    if (i == 0) {
                        memories[i] =
                                requireNonNullElse(memoryFactory, ByteBufferMemory::new)
                                        .apply(requireNonNullElse(memoryLimits, limits));
                    } else {
                        memories[i] =
                                requireNonNullElse(memoryFactory, ByteBufferMemory::new)
                                        .apply(limits);
                    }
                }
            }

            for (var e : exports.values()) {
                switch (e.exportType()) {
                    case FUNCTION:
                        {
                            if (e.index()
                                    >= module.functionSection().functionCount()
                                            + mappedHostImports.functionCount()) {
                                throw new InvalidException("unknown function " + e.index());
                            }
                            break;
                        }
                    case GLOBAL:
                        {
                            if (e.index()
                                    >= module.globalSection().globalCount()
                                            + mappedHostImports.globalCount()) {
                                throw new InvalidException("unknown global " + e.index());
                            }
                            break;
                        }
                    case TABLE:
                        {
                            if (e.index()
                                    >= module.tableSection().tableCount()
                                            + mappedHostImports.tableCount()) {
                                throw new InvalidException("unknown table " + e.index());
                            }
                            break;
                        }
                    case MEMORY:
                        {
                            var memoryCount =
                                    module.memorySection()
                                            .map(MemorySection::memoryCount)
                                            .orElse(0);
                            if (e.index() >= memoryCount + mappedHostImports.memoryCount()) {
                                throw new InvalidException("unknown memory " + e);
                            }
                            break;
                        }
                }
            }

            if (machineFactory == null) {
                machineFactory = InterpreterMachine::new;
            }

            return new Instance(
                    module,
                    globalInitializers,
                    memories,
                    dataSegments,
                    functions,
                    types,
                    functionTypes,
                    mappedHostImports,
                    tables,
                    elements,
                    module.tagSection().map(TagSection::types).orElse(null),
                    exports,
                    machineFactory,
                    tableFactory,
                    globalFactory,
                    initialize,
                    start,
                    listener,
                    functionReferences,
                    gcReferences,
                    internalize);
        }
    }
}
