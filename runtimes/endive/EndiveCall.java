import run.endive.wasm.Parser;
import run.endive.runtime.Instance;

import java.io.BufferedWriter;
import java.io.IOException;
import java.io.OutputStreamWriter;
import java.io.PrintWriter;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

final class EndiveCall {
    private static final long MAX_U32 = 4294967295L;

    private EndiveCall() {}

    public static void main(String[] args) {
        int code = run(args);
        if (code != 0) {
            System.exit(code);
        }
    }

    private static int run(String[] args) {
        if (args == null || args.length != 4) {
            System.err.println("usage: EndiveCall <module.wasm> <export> <A_U32> <B_U32>");
            return 2;
        }
        Path modulePath = Path.of(args[0]);
        String exportName = args[1];

        long a = parseU32(args[2], "A_U32");
        if (a < 0) return 2;
        long b = parseU32(args[3], "B_U32");
        if (b < 0) return 2;

        byte[] wasm;
        try {
            wasm = Files.readAllBytes(modulePath);
        } catch (IOException e) {
            System.err.println("error: cannot read module: " + e.getMessage());
            return 2;
        }

        run.endive.wasm.WasmModule module;
        try {
            module = Parser.parse(wasm);
        } catch (Throwable t) {
            System.err.println("error: module parse failed: " + t.getMessage());
            return 3;
        }

        Instance instance;
        try {
            instance = Instance.builder(module).build();
        } catch (Throwable t) {
            System.err.println("error: instance build failed: " + t.getMessage());
            return 3;
        }

        run.endive.runtime.ExportFunction exportFn;
        try {
            exportFn = instance.export(exportName);
        } catch (Throwable t) {
            System.err.println("error: export lookup failed: " + t.getMessage());
            return 3;
        }
        if (exportFn == null) {
            System.err.println("error: export '" + exportName + "' is missing");
            return 3;
        }

        run.endive.wasm.types.FunctionType ft = instance.exportType(exportName);
        java.util.List<run.endive.wasm.types.ValType> expectedParams = java.util.List.of(run.endive.wasm.types.ValType.I32, run.endive.wasm.types.ValType.I32);
        java.util.List<run.endive.wasm.types.ValType> expectedReturns = java.util.List.of(run.endive.wasm.types.ValType.I64);
        if (!ft.params().equals(expectedParams) || !ft.returns().equals(expectedReturns)) {
            System.err.println("ABI mismatch for " + exportName + ": params=" + ft.params() + " returns=" + ft.returns());
            return 6;
        }

        long[] result;
        try {
            result = (long[]) exportFn.apply((int) a, (int) b);
        } catch (Throwable t) {
            System.err.println("error: trap: " + t.getMessage());
            return 5;
        }
        if (result == null || result.length != 1) {
            System.err.println("error: result arity error (expected 1, got "
                    + (result == null ? "null" : result.length) + ")");
            return 6;
        }

        PrintWriter out = new PrintWriter(
                new BufferedWriter(new OutputStreamWriter(System.out, StandardCharsets.UTF_8)), true);
        out.println(Long.toUnsignedString(result[0]));
        out.flush();
        if (out.checkError() || System.out.checkError()) {
            System.err.println("error: failed to write output");
            return 9;
        }
        return 0;
    }

    private static long parseU32(String token, String name) {
        if (token == null || token.isEmpty()) {
            System.err.println("error: malformed " + name + " (empty)");
            return -1;
        }
        for (int i = 0; i < token.length(); i++) {
            char c = token.charAt(i);
            if (c < '0' || c > '9') {
                System.err.println("error: malformed " + name + " (non-digit)");
                return -1;
            }
        }
        long v;
        try {
            v = Long.parseLong(token);
        } catch (NumberFormatException e) {
            System.err.println("error: malformed " + name + " (bad integer)");
            return -1;
        }
        if (v < 0 || v > MAX_U32) {
            System.err.println("error: " + name + " out of unsigned 32-bit range");
            return -1;
        }
        return v;
    }
}
