# Import and replay Blood unit tests

Build VialCheck, then run this command from the project root.

```sh
vialcheck import tests --project . --source tests/import/cases.blood
```

The source path is relative to the project. The default frontend is Blood.
The command writes a version 1 JSON report containing `scenarios` and
`exclusions`. Each item keeps the test ID and its source path, line and column.
Lines and columns start at 1.

## Supported tests

The importer recognizes a small source subset. Start with the
[public Blood fixture](../../tests/import/cases.blood). The named test has
three distinct `u32` bindings. The first is a decimal literal initial state.
The next two each call a service with one decimal `u32` argument, in source
order. A layer in the same file supplies each one-argument `u32` operation.
The operation returns a literal on a literal equality match, and another
literal otherwise. The final assertion nests two calls to `consume`, converts
each result with `.to_u32()` and compares the final value with a `u32` literal.

The report includes the initial state, request arguments, recorded replies
and expected value. Tests in recognized blocks outside the subset appear in
`exclusions` with a reason. The fixture with an unavailable external service
has reason `recorded fixture unavailable`. Parameterized tests and general
Blood programs are outside the subset.

## Replay the fixture

Run the public check from the VialCheck checkout.

```sh
bash tests/acceptance/import/verify.sh
```

Install Blood, Python 3, Rust and Cargo, wasm-tools, Java 21 and Wasmtime.
Use the paired-capture compiler and standard library store. Set
`CAPTURE_COMPILER`, `CAPTURE_CLANG`, `CAPTURE_STD_STORE`,
`CAPTURE_COMPILER_SHA256`, `ENDIVE_JARS` and `WASMTIME` as for the
[runtime acceptance check](../../tests/acceptance/runtime/verify.sh).

The check first runs the Blood unit test. It then uses BIR and WASM from one
compilation and runs the same transition in BIR, Wasmtime and Endive.
The exported transition is `consume(u32, u32) -> u64`. Replay uses the recorded
replies. BIR supplies the intermediate comparison baseline and the imported
assertion supplies the final expected value. All three engines observe 22,
then 42. A copy with expected value 43 reproduces the original case ID and
reports the first difference at the second step, in `/result/value`.

Use the runner directly with the following arguments.

```sh
python3 src/comparison/replay/replay-imported-test.py \
  REPORT PAIR COMPILER WASMTIME ENDIVE_CALL COMPARATOR NEW_OUTPUT --case-id ID
```

Use a new output directory for each run. Exit 0 means the case passed.
Exit 1 identifies a divergence. Exit 2 identifies invalid inputs or an
execution error.
