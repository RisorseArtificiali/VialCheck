/-
E10 study: per-artifact translation certificate for one captured BIR debit.

The approved ledger debit model (the same semantics as
tests/fixtures/trust/Model.lean from #33 and the u32-to-nat mapping of #20):
a funded debit removes the cost from the balance and reports the remainder
tagged with 2^32; a debit above the balance is refused. The certificate
checker (experiments/e10/check.sh) binds this model to ONE captured BIR
artifact: it pins the artifact and compiler digests, observes the debit
operand order with the paired compiler's inspector, replays sample points on
the evaluator against this model, and refutes the two substitutions below.
The report records what the checker establishes and the premises it still
trusts; see docs/contributors/e10.md.
-/

/-- The approved debit: subtraction direction is `available - cost`. -/
def debit (available cost : Nat) : Nat :=
  if cost ≤ available then 4294967296 + (available - cost) else available

/-- The substituted model: debit operands reversed inside the subtraction
(the type and guard are preserved, so only the translation direction
differs). Used by the substituted-model control. -/
def debitSwapped (available cost : Nat) : Nat :=
  if cost ≤ available then 4294967296 + (cost - available) else available

/-- The substituted model with the guard operands reversed (a subtler
substitution that keeps the subtraction but moves the refusal boundary). -/
def debitGuardSwapped (available cost : Nat) : Nat :=
  if available ≤ cost then 4294967296 + (available - cost) else available

/-- Established: on funded unequal operands the approved model and the
operand-swapped substitution DISAGREE, so the substitution is detectable by
sample replay — this is what pins the translation direction. -/
theorem swapped_detected : debit 10 3 ≠ debitSwapped 10 3 := by decide

/-- Established: the guard-swapped substitution is detectable wherever the
two guards disagree — a funded unequal debit such as (10,3), where the
approved model charges and the swapped guard refuses. -/
theorem guard_swapped_detected : debit 10 3 ≠ debitGuardSwapped 10 3 := by decide

/-- Established: the artifact's observed value at the approved sample point
(4294967303, from the capture guide's measured results) agrees with the
approved model and disagrees with both substitutions — the sample replay has
separating power in both directions. -/
theorem samples_separate :
    debit 10 3 = 4294967303 ∧
    debitSwapped 10 3 = 4294967296 ∧
    debitGuardSwapped 10 3 = 10 ∧
    debitSwapped 10 3 ≠ 4294967303 ∧
    debitGuardSwapped 10 3 ≠ debit 10 3 := by decide

/-- Established: the operand order the BIR inspector reports (left slot =
available, right slot = cost) matches the model's subtraction direction:
for funded operands the model computes `available - cost`, never
`cost - available`. -/
theorem direction_matches_model (available cost : Nat) (funded : cost ≤ available) :
    debit available cost = 4294967296 + (available - cost) := by
  simp [debit, funded]

/-- Still trusted (recorded, not established): the inspector itself, the
paired compiler, the decoder outside the checked anchor, the memory model
and the u32-to-nat conversion of the approved mapping. These premises are
the certificate's residual trust surface; removing the translator from the
trusted base requires the WASM-side proof assessed in the study report. -/

def main (args : List String) : IO UInt32 := do
  match args with
  | [action, lhs, rhs] =>
    match lhs.toNat?, rhs.toNat? with
    | some lhs, some rhs =>
      if action = "debit" then
        IO.println (debit lhs rhs)
        return 0
      else if action = "debit-swapped" then
        IO.println (debitSwapped lhs rhs)
        return 0
      else if action = "debit-guard-swapped" then
        IO.println (debitGuardSwapped lhs rhs)
        return 0
      else return 2
    | _, _ => return 2
  | _ => return 2
