# Read verification results for one goal

Use `vialcheck agent` to read the outcome of an individual goal or compare
two verification runs. The [result schema](../../schemas/result-v1.json)
identifies a run with a revision supplied by the caller. Use the same
revision when you request context.

## Collect proof receipts

Save the JSON output from `vialcheck proof check` inside the project.
The collection request has version 1 and one entry per goal. Each entry
gives the receipt path, relevant lemmas and the argument list needed to
try that goal again. For example, a single-goal request can use this form.

```json
{
  "version": 1,
  "entries": [
    {
      "receipt": "proof-output.json",
      "lemmas": ["Nat.le_refl"],
      "reproducer": {
        "program": "vialcheck",
        "arguments": [
          "proof", "check", "--report", "obligations.json",
          "--goal", "inventory/source/consume/add/arithmetic",
          "--statement", "successfulUpdate", "--specification", "Specification.lean"
        ]
      }
    }
  ]
}
```

The collector reads the actual goal position and outcome from the receipt.
It validates the argument list and preserves it as data. The agent commands
do not run that list. When a receipt lacks a goal association, provide a
complete record that follows the result schema.

```sh
revision=$(git rev-parse HEAD)
vialcheck agent collect . proof-receipts.json "$revision" > result.json
```

## Inspect one goal or a change

```sh
vialcheck agent next . result.json "$revision"
vialcheck agent explain . result.json "$revision" "$goal" --text
vialcheck agent context . result.json "$revision" "$goal"
vialcheck agent affected . result.json "$revision" "$changed_path_or_premise"
vialcheck agent diff . result.json "$revision" previous.json "$previous_revision"
```

`next` selects the first goal that needs attention in the result order.
`explain` gives the status, reason and next action. `context` adds the
source position, premises, relevant lemmas, last failure and reproducer
for that goal. `affected` selects results with the given source path,
premise or dependency. `diff` compares the status and reason of each
stable goal ID.

The default [machine response](../../schemas/context-v1.json) uses the
same result as the terminal view. A timeout and a checked counterexample
have distinct causes and actions. An obsolete revision or missing goal
returns exit 2 with a stale diagnostic. Other invalid input also returns
exit 2. A successful read returns exit 0 even when the goal remains open.

Run the fixture with the Blood and Lean toolchains on PATH.

```sh
bash tests/acceptance/agent/verify.sh
```

## Watch stream

Result documents like this one are what
[`vialcheck watch`](watch.md) reconstructs incrementally: the watch's final
current completion carries the same revision and goal set as a standalone
one-shot `agent collect` run on the same inputs.
