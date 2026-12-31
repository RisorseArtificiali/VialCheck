# `vialcheck scope`

Use `vialcheck scope` to inspect the operations selected for a project and the
version 1 contracts that cover them.

## Usage

```sh
vialcheck scope --project PROJECT --source SOURCE [--source SOURCE ...] \
  (--function FUNCTION | --module MODULE | --path PATH) \
  [--property PROPERTY ...] [--contracts CONTRACTS]
```

- `--project` selects the project root.
- Repeat `--source` to provide explicit Blood files. Each path is relative to
  the project root.
- Choose exactly one of `--function`, `--module`, or `--path`.
- Repeat `--property` to narrow a selection to the listed properties.
- Use `--contracts` to read a version 1 contract document.

## Two-module example

This project contains `scheduler` and `helper` modules in two Blood source
files. All paths are relative to the project root.

```text
example/
  src/core/scheduler.blood
  src/core/helper.blood
  contracts.json
```

Select `scheduler.dispatch` while supplying both source files:

```sh
vialcheck scope \
  --project ./example \
  --source src/core/scheduler.blood \
  --source src/core/helper.blood \
  --function scheduler.dispatch \
  --contracts contracts.json
```

Use `--module scheduler` instead to select the scheduler module's public
entries. Use `--path src/core` instead to select entries from the supplied
source file inventory underneath that complete path component. The path is
not a prefix match.

A version 1 contract document for `helper.Storage.read` is:

```json
{
  "schema_version": 1,
  "contracts": [
    {
      "operation": "helper.Storage.read",
      "contract_id": "storage-read"
    }
  ]
}
```

Pass that document with `--contracts contracts.v1.json`. `schema_version` must
be `1`; `contracts` is an array whose rows each have a nonempty `operation`
and `contract_id` string.

`--property` is repeatable and associates findings with each listed property.
Without it, the default property is the selected entry for each root.

## Scope report

- **Scope roots** are qualified entry names in the report.
- **Findings** retain source paths relative to the project root.
- **contract_bound** means the selected operation has a bound contract.
- **missing_contract** means the selected operation has no bound contract.
- **invalid_contract** means a duplicate operation binding exists for a
  boundary; the analysis report still succeeds.
- **unresolved_boundary** means the analyzer could not resolve a call, such as
  a call to a missing helper.

The ok field records whether scope analysis completed. Use contract_coverage_complete to check contract coverage.

`contract_coverage_complete` is `false` when any boundary is missing, invalid,
or unresolved. This blocks full certification. A `true` value means all
boundaries were covered by contract bindings. Approval and proof remain
separate requirements.

`evidence_status: assumed` describes a plain bound contract.
`evidence_status: unresolved` describes a gap. `tested` means verified against
concrete provider observations. `proved` means a discharged, kernel-checked
contract. Both `tested` and `proved` are independent of a binding in the JSON
contract file.

The analysis covers explicit effects, internal providers, and imports
conservatively. Unresolved edges remain visible in the report.

An unreadable or malformed contract document is an input error.

## Contract test evidence

The provider case tests are contract test evidence: they exercise provider
operations against the declared contracts. The executable acceptance check is
[tests/acceptance/scope/verify.sh](../../tests/acceptance/scope/verify.sh).
Its fixture requires Blood, Clang, and Python.

The storage cases are `tested` evidence.

```sh
bash tests/acceptance/scope/verify.sh
```
