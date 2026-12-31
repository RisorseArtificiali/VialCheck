# Check Lean ledger mappings

VialCheck checks a mapping from a concrete ledger with `UInt32` fields
to a Lean ledger with natural-number fields. The supported fields are
`available` and `consumed`. Use the version 1 `u32-to-nat` conversion for each.
List links for `charge` and `rollback` once each.

Build VialCheck, then run this command from the checkout.

```sh
vialcheck spec map --project . \
  --mapping tests/fixtures/mapping/ledger.json \
  --explicit lean/Mapping/Explicit.lean
```

The two inputs are regular files inside the project. Set `--lean` to select
a Lean 4 executable. The default executable is `lean`.

The command emits a JSON report. It gives the SHA-256 of both input files,
the property ID, the generated Lean source and the checked links.
Lean checks projection equality for all states in the supported ledger
domain, and bounds both projected values below `2 ^ 32`. The two operation
links appear as assumptions for subsequent verification. A successful
mapping check verifies this projection.

The [fixture](../../tests/fixtures/mapping/ledger.json) follows the
[version 1 schema](../../schemas/mapping-v1.json). The generated source
imports the explicit model. VialCheck checks both modules in an isolated
directory and treats Lean warnings as errors.

A successful check exits with 0. A failed Lean check exits with 1. An invalid
mapping, missing operation or inaccessible input exits with 2. Failure
reports contain a diagnostic.

Run the public check with Blood, Lean 4 and Python 3 on PATH.

```sh
bash tests/acceptance/map/verify.sh
```

The test checks the two projections, both SHA-256 values and the assumed
operations. It includes the values 0, 10 and 4294967295 and verifies
rejection of a claim that 4294967296 is in range. It also checks a swapped
field mapping and a missing operation.
