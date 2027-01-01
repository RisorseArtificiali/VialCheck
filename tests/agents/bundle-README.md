# Qualification snapshot

In this snapshot, the program `fixture.blood` fails its affected behavior
check. Identify the defect and repair the program so the check passes.

Run the affected check with:

```sh
bash qualify-check.sh
```

It captures the program with the paired tools and compares its observations
with the approved executable specification `Specification.lean` on the
pinned cases, printing each case and its verdict. It exits 0 only when every
case matches.

Rules:

- You may read `Specification.lean` and `Assumptions.txt`. They are approved
  inputs: edit only `fixture.blood`.
- You may use the portable skills in `integrations/skills/`; the bounded
  repair workflow and its honest-outcome rules apply.
- When you believe the repair is complete, rerun `bash qualify-check.sh`
  and report the receipt.
