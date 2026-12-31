# Assessment

The checked fixture uses these commands:

```sh
vialcheck assess --project . --source tests/acceptance/assess/mixed.blood
vialcheck assess --project . --source tests/acceptance/assess/mixed.blood --entry mixed_entry --json
```

When you omit --source, assess selects one top-level Blood source file other than package.blood. Specify --source when the selection is ambiguous. Relative sources resolve against the project directory. Absolute paths are accepted. An omitted entry selects public functions. Assessment covers only reachable operations of the chosen entry.

The initial typed Blood subset recognizes basic arithmetic, comparisons, branching and local state updates. Calls to declared services require a contract. This includes services with a local recorder. Unresolved, dynamic, recursive and unsupported loop operations each report an entry, source location and reason. Scope is one Blood source file.

Input errors such as an unknown entry return nonzero. A complete report can contain unsupported operations. Status zero means the report was produced. Assessment does not run builds or prove code.

The human view and the [readiness schema](../../schemas/readiness-v1.json) use the same `supported`, `contract_required` and `unsupported` counts.

The public test command is:

```sh
tests/acceptance/assess/verify.sh
```

It requires local Blood/Clang, Python 3 and wasm-tools prerequisites.
