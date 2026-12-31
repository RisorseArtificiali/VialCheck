# Qualify a user project

The [inventory example](../../examples/user-project/README.md) shows a
complete check on a standalone Blood package. It uses a typed storage
provider, manual and inferred mappings, a Lean specification and real
runtime observations. Install the tools in the
[Blood capture](capture.md) and [runtime](runtime.md) guides. Put Lean 4,
Blood, WASM tooling and Python 3 on PATH. Set `CAPTURE_COMPILER`,
`CAPTURE_CLANG`, `CAPTURE_STD_STORE` and `ENDIVE_JARS` as described there.

Run the qualification and keep the reports.

```sh
bash tests/user-project/verify.sh ./inventory-evidence
```

The procedure assesses the Blood entry and binds the supplied storage
contract through the scope CLI. It checks the Lean review and reads
the separate owner decision. It inspects both real capture profiles.
It supplies the example's explicit mapping choices through
`vialcheck mapping validate`, then repeats the correspondence step with
source-order inference. It derives the selected proof goals from
assessment and mapping receipts. Lean checks the supplied proofs for both targets. The report also records
the automatic attempt and any residual goals.

The procedure checks the real BIR and WASM results against executable Lean
for the same four inputs. Wasmtime and Endive run the WASM artifact. A
second capture adds a duplicate request to the storage recorder. The
three engines detect two requests where the unchanged Lean specification
requires one. The report retains the specific differences.

Read `report.json` for the breakdown by profile and target. It lists
automated work, the manual mappings, the runtime engines and the remaining
storage assumptions. Read the underlying goal, mapping and runtime JSON
files for complete receipts. An external storage implementation still
has to satisfy its own contract.

Run the release-approval control and all the checks together.

```sh
bash tests/acceptance/userproof/verify.sh
```
