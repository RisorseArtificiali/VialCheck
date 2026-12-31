# Generate proof obligations

Use the Lean generator with a version 1 program descriptor.

```sh
lean --run lean/Obligations/Generate.lean tests/fixtures/goals/program.json
```

The [fixture](../../tests/fixtures/goals/program.json) describes pure
arithmetic, a bounded machine with memory and calls, and a typed provider.
It gives source positions in the [Blood source](../../tests/fixtures/goals/program.blood).
The [schema](../../schemas/obligation-v1.json) describes the report and gives
the input descriptor in `$defs.program`.

The descriptor names the property, target, profile, entrypoints and
functions. It includes the target, Lean specification and assumptions
digests. Each operation has a stable local ID and source position, with
optional bound, contract or callee. Premises and dependencies use stable IDs.
Supply digests from the artifact and specification stages of your workflow.

## Read the report

The generator visits functions reachable from the declared entrypoints.
It emits open obligations for initialization, arithmetic, state steps,
bounded loops, memory, calls, requests, replies and progress in the
declared profile. It reports the source, target, bound, contract, premises
and dependencies of each obligation. The report retains the input digests.

An operation that requires a missing bound, call target or contract
produces a coverage gap. The `affected_goals` list names the obligations
that could not be generated for that operation. Check both `goals` and
`gaps` before using the report in proof planning.

Goal IDs combine property, target, function, operation and obligation
kind. Moving a source position or editing an unrelated function preserves
the existing IDs. Reports sort goals and gaps by ID. With identical inputs,
two runs give identical JSON.

Exit 0 returns a report, which can contain open obligations and coverage
gaps. Exit 2 reports an invalid descriptor or an input error.

Run the fixture with Blood, Lean 4 and Python 3 on PATH.

```sh
bash tests/acceptance/goals/verify.sh
```
