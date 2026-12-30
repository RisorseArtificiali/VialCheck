import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.*;
import run.endive.wasm.WasmModule;
import run.endive.wasm.Parser;
import run.endive.wasm.types.FunctionType;
import run.endive.wasm.types.ValType;
import run.endive.runtime.ExportFunction;
import run.endive.runtime.Instance;

public final class EndiveTrace {
    public static void main(String[] args) {
        try {
            run(args);
        } catch (Exception e) {
            System.err.println("error: " + e.getMessage());
            System.exit(1);
        }
    }

    static void run(String[] args) throws Exception {
        if (args.length != 6) {
            throw new IllegalArgumentException("usage: EndiveTrace MODE WASM INIT_EXPORT STEP_EXPORT STATE_EXPORT INITIAL_U32");
        }
        String mode = args[0];
        String wasmPath = args[1];
        String initExport = args[2];
        String stepExport = args[3];
        String stateExport = args[4];
        long initialU32;
        try {
            if (!isAsciiDecimal(args[5])) throw new NumberFormatException("not ASCII decimal");
            initialU32 = Long.parseLong(args[5]);
        } catch (NumberFormatException e) {
            throw new IllegalArgumentException("INITIAL_U32 must be an unsigned decimal u32: " + args[5]);
        }
        if (initialU32 < 0 || initialU32 > 0xFFFFFFFFL) {
            throw new IllegalArgumentException("INITIAL_U32 out of range: " + args[5]);
        }
        if (!mode.equals("explicit") && !mode.equals("instance")) {
            throw new IllegalArgumentException("MODE must be 'explicit' or 'instance': " + mode);
        }

        byte[] wasm = Files.readAllBytes(Paths.get(wasmPath));
        WasmModule module = Parser.parse(wasm);

        Instance instance = null;
        ExportFunction initFn = null;
        ExportFunction stepFn = null;
        ExportFunction stateFn = null;
        if (mode.equals("instance")) {
            instance = Instance.builder(module).build();
            initFn = resolve(instance, initExport);
            stepFn = resolve(instance, stepExport);
            stateFn = resolveState(instance, stateExport);
            validateInit(instance, initFn, initExport);
            validateStep(instance, stepFn, stepExport, mode);
            initFn.apply((int) initialU32);
        } else {
            instance = Instance.builder(module).build();
            stepFn = resolve(instance, stepExport);
            validateStep(instance, stepFn, stepExport, mode);
        }

        long state = initialU32;
        int index = 0;
        BufferedReader reader = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        String line;
        while ((line = reader.readLine()) != null) {
            if (line.strip().isEmpty()) continue;
            String[] parts = line.strip().split("\\s+");
            if (parts.length != 2) {
                throw new IllegalArgumentException("malformed command: expected 'step N' or 'restart N': " + line);
            }
            String cmd = parts[0];
            long n;
            try {
                if (!isAsciiDecimal(parts[1])) throw new NumberFormatException("not ASCII decimal");
                n = Long.parseLong(parts[1]);
            } catch (NumberFormatException e) {
                throw new IllegalArgumentException("malformed command: N must be unsigned decimal u32: " + parts[1]);
            }
            if (n < 0 || n > 0xFFFFFFFFL) {
                throw new IllegalArgumentException("malformed command: N out of range: " + parts[1]);
            }
            if (!cmd.equals("step") && !cmd.equals("restart")) {
                throw new IllegalArgumentException("malformed command: expected 'step N' or 'restart N': " + line);
            }

            long effect = 0;
            if (cmd.equals("restart")) {
                if (mode.equals("instance")) {
                    instance = Instance.builder(module).build();
                    initFn = resolve(instance, initExport);
                    stepFn = resolve(instance, stepExport);
                    stateFn = resolveState(instance, stateExport);
                    validateInit(instance, initFn, initExport);
                    validateStep(instance, stepFn, stepExport, mode);
                    initFn.apply((int) n);
                    long[] observedRestart;
                    try {
                        observedRestart = stateFn.apply();
                    } catch (Exception e) {
                        System.out.println(index + "\t-\t0");
                        throw new IllegalStateException("missing_state_field:value; restart state read failed: " + e.getMessage(), e);
                    }
                    if (observedRestart == null || observedRestart.length != 1) {
                        System.out.println(index + "\t-\t0");
                        throw new IllegalStateException("missing_state_field:value; restart state missing");
                    }
                    state = observedRestart[0] & 0xFFFFFFFFL;
                } else {
                    instance = Instance.builder(module).build();
                    stepFn = resolve(instance, stepExport);
                    validateStep(instance, stepFn, stepExport, mode);
                    state = n;
                }
                effect = 0;
            } else {
                if (mode.equals("instance")) {
                    long[] result = stepFn.apply((int) n);
                    if (result == null || result.length != 1) {
                        throw new IllegalStateException("step result missing");
                    }
                    long effectValue = (result[0] >>> 32) & 0xFFFFFFFFL;
                    long queried;
                    try {
                        queried = stateFn.apply()[0];
                    } catch (Exception e) {
                        System.out.println(index + "\t-\t" + effectValue);
                        throw new IllegalStateException("missing_state_field:value; state read failed: " + e.getMessage(), e);
                    }
                    if ((queried & 0xFFFFFFFFL) != (result[0] & 0xFFFFFFFFL)) {
                        throw new IllegalStateException("state mismatch: queried " + (queried & 0xFFFFFFFFL) + " vs low32 of step result " + (result[0] & 0xFFFFFFFFL));
                    }
                    state = queried & 0xFFFFFFFFL;
                    effect = effectValue;
                } else {
                    long[] result = stepFn.apply((int) state, (int) n);
                    if (result == null || result.length != 1) {
                        throw new IllegalStateException("step result missing");
                    }
                    state = result[0] & 0xFFFFFFFFL;
                    effect = (result[0] >>> 32) & 0xFFFFFFFFL;
                }
            }
            System.out.println(index + "\t" + state + "\t" + effect);
            if (System.out.checkError()) throw new java.io.IOException("failed to write trace");
            index++;
        }
    }

    private static boolean isAsciiDecimal(String token) {
        return token != null && token.matches("[0-9]+");
    }

    static ExportFunction resolve(Instance instance, String name) throws Exception {
        if (name == null || name.equals("-")) {
            throw new IllegalArgumentException("missing export: " + name);
        }
        ExportFunction fn = instance.export(name);
        if (fn == null) {
            throw new IllegalArgumentException("missing export: " + name);
        }
        return fn;
    }

    static ExportFunction resolveState(Instance instance, String name) throws Exception {
        try {
            ExportFunction fn = resolve(instance, name);
            validateState(instance, fn, name);
            return fn;
        } catch (Exception e) {
            throw new IllegalArgumentException("missing_state_field:value; state export " + name + ": " + e.getMessage(), e);
        }
    }

    static FunctionType exportType(Instance instance, ExportFunction fn, String name) throws Exception {
        FunctionType type = instance.exportType(name);
        if (type == null) {
            throw new IllegalArgumentException("missing_state_field:" + name + ": export type unavailable");
        }
        return type;
    }

    static boolean matches(List<ValType> actual, ValType... expected) {
        if (actual == null || actual.size() != expected.length) return false;
        for (int i = 0; i < expected.length; i++) {
            if (actual.get(i) == null || actual.get(i).opcode() != expected[i].opcode()) return false;
        }
        return true;
    }

    static void validateInit(Instance instance, ExportFunction fn, String name) throws Exception {
        FunctionType type = exportType(instance, fn, name);
        List<ValType> params = type.params();
        List<ValType> returns = type.returns();
        if (!matches(params, ValType.I32)) {
            throw new IllegalArgumentException("wrong ABI for export " + name + ": expected params [I32], got " + params);
        }
        if (!matches(returns)) {
            throw new IllegalArgumentException("wrong ABI for export " + name + ": expected returns [], got " + returns);
        }
    }

    static void validateStep(Instance instance, ExportFunction fn, String name, String mode) throws Exception {
        FunctionType type = exportType(instance, fn, name);
        List<ValType> params = type.params();
        List<ValType> returns = type.returns();
        if (mode.equals("instance")) {
            if (!matches(params, ValType.I32)) {
                throw new IllegalArgumentException("wrong ABI for export " + name + ": expected params [I32], got " + params);
            }
            if (!matches(returns, ValType.I64)) {
                throw new IllegalArgumentException("wrong ABI for export " + name + ": expected returns [I64], got " + returns);
            }
        } else {
            if (!matches(params, ValType.I32, ValType.I32)) {
                throw new IllegalArgumentException("wrong ABI for export " + name + ": expected params [I32,I32], got " + params);
            }
            if (!matches(returns, ValType.I64)) {
                throw new IllegalArgumentException("wrong ABI for export " + name + ": expected returns [I64], got " + returns);
            }
        }
    }

    static void validateState(Instance instance, ExportFunction fn, String name) throws Exception {
        FunctionType type = exportType(instance, fn, name);
        List<ValType> params = type.params();
        List<ValType> returns = type.returns();
        if (!matches(params)) {
            throw new IllegalArgumentException("wrong ABI for export " + name + ": expected params [], got " + params);
        }
        if (!matches(returns, ValType.I32)) {
            throw new IllegalArgumentException("wrong ABI for export " + name + ": expected returns [I32], got " + returns);
        }
    }
}
