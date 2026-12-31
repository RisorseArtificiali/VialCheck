# Check a proof obligation

Use `vialcheck proof` with a version 1 [obligation report](goals.md) and
Lean 4 on `PATH`. Use Lean inputs and imports that you trust. Lean can
execute code during elaboration. The resource limits help control proof
search on those inputs.

Add a `statement_bindings` array to the input program descriptor. Each
entry gives a generated `goal_id` and the `statement` name from the Lean
specification. The name must refer to a definition of type `Prop`. Review
the mapping as part of the proof inputs. The checker uses the specified
mapping and checks the named proposition in the Lean kernel.

For example, use the following binding with the corresponding goal and
specification from your project.

```json
{
  "statement_bindings": [
    {
      "goal_id": "rollback/source/example.budget/consume/arithmetic",
      "statement": "consumption_preserves_bound"
    }
  ]
}
```

Generate the report with a descriptor that includes the SHA-256 digest of
that Lean specification. List and explain the goals before you check one.
Goals without a statement binding stay open and visible in the report.

```sh
goal=rollback/source/example.budget/consume/arithmetic
vialcheck proof list --report obligations.json
vialcheck proof explain --report obligations.json --goal "$goal"
vialcheck proof export --report obligations.json --goal "$goal" \
  --statement consumption_preserves_bound
vialcheck proof check --report obligations.json --goal "$goal" \
  --statement consumption_preserves_bound --specification GoalSpec.lean
```

Use `--project PATH` to select a project instead of the current directory.
Supply the report, specification and proof as paths relative to that
project. Use `--lean PATH` to select the Lean executable.

`export` gives the Lean candidate source. Automatic checking tries a fixed
sequence of simplification, rewriting, arithmetic, bit-vector and case
strategies. It records `assistance` as `none`. If the goal stays open, use
its residuals to prepare a proof. For a manual proof, add `--mode manual
--proof Proof.lean`. Define `theorem candidate` in the proof fragment. Use
`--proof-symbol NAME` for a different declaration. Manual mode defaults to
`--assistance human`. Use `--assistance agent` to record external assistance.
Use `--mode counterexample` with a Lean proof of the negated proposition.

The audit checks the exact proposition or its negation and lists the
transitive axioms of the checked term. The allowed axioms are `propext`,
`Classical.choice` and `Quot.sound`. An admitted theorem or a theorem that
requires a custom axiom fails this audit. For `open`, the JSON outcome gives
the residual goals and their source positions in the staged proof.

The default limits per Lean proof stage are `--wall-ms 8000`,
`--memory-mib 4096` and `--heartbeats 250000`. VialCheck samples each Lean
process's resident memory and also passes the limits for Lean memory and
elaboration heartbeats. Use the same Lean toolchain and limits to compare
residuals across runs. A check receipt records the selected goal, the exact
specification digest, mode, assistance, limits, stage and outcome.

| Exit | Result |
| --- | --- |
| 0 | Listed, explained, exported or proved |
| 1 | Refuted, open, rejected proof, timeout, memory limit or heartbeat limit |
| 2 | Invalid input or an infrastructure error |

Run the public checks from a clean checkout with Blood, Lean 4 and Python 3
on `PATH`.

```sh
bash tests/acceptance/tactics/verify.sh
```
