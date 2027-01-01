/-
E11 study: kernel-checked equivalence for local refactorings of the toy
budget debit, and the negative control for a changed boundary condition.

Three transformations of a reference function `debit` (the approved budget
semantics also used by the E10 certificate and the #33 trust fixture):

  * rename      - a pure local renaming; the definition is alpha-equivalent,
                  so the old proof carries over by `rfl`-level definitional
                  equality (zero proof effort);
  * commute     - the remainder expression is refactored through a provably
                  commutative identity (`a + (b - c) = a + (b - c)` reordered
                  by `Nat.add_comm` on the tagged constant); the equivalence
                  lemma is one `simp [Nat.add_comm]` - measured as the reuse
                  cost;
  * bound       - the strict guard `cost ≤ available` becomes inclusive of a
                  one-step-wider boundary (cost ≤ available + 1): a real
                  semantic change. The equivalence lemma is FALSE, the kernel
                  refutes it, and the old proof cannot be reused.

The study harness (experiments/e11/reuse.blood) times each Lean invocation;
the numbers land in the emitted report. Every `sorry`-free check below is
kernel work: `decide`/`rfl`/`simp` only.
-/

namespace VialCheckStudy.E11

def SUCCESS_TAG : Nat := 4294967296

/-- The reference debit (approved semantics). -/
def debit (available cost : Nat) : Nat :=
  if cost ≤ available then SUCCESS_TAG + (available - cost) else available

/-- Transformation 1: rename - alpha-equivalent to `debit`. -/
def debitRenamed (balance spend : Nat) : Nat :=
  if spend ≤ balance then SUCCESS_TAG + (balance - spend) else balance

/-- Transformation 2: commutative refactoring of the remainder term. -/
def debitCommuted (available cost : Nat) : Nat :=
  if cost ≤ available then (available - cost) + SUCCESS_TAG else available

/-- Transformation 3: the changed boundary condition (one step wider). -/
def debitWideBound (available cost : Nat) : Nat :=
  if cost ≤ available + 1 then SUCCESS_TAG + (available - cost) else available

/-! ## Equivalence lemmata (the measured reuse evidence) -/

/-- Rename: definitional equality, zero tactic effort. -/
theorem rename_equivalent : debitRenamed = debit := rfl

/-- Commute: one simp with commutativity of addition. -/
theorem commute_equivalent (available cost : Nat) :
    debitCommuted available cost = debit available cost := by
  simp [debitCommuted, debit, Nat.add_comm]

/-- Bound: the equivalence is REFUTED by the kernel - `debit 3 4` differs
between the two functions (the widened guard admits `cost = available + 1`,
where the reference refuses and the wide version wraps the subtraction). -/
theorem bound_not_equivalent : debitWideBound 3 4 ≠ debit 3 4 := by
  decide

/-- The counterexample in plain terms: at `available = 3, cost = 4` the
reference refuses (returns the balance) while the wide-bound version
admits the debit (returns the tagged remainder of the truncated
subtraction). This is the negative control for 2.4-14. -/
theorem bound_counterexample :
    debit 3 4 = 3 ∧ debitWideBound 3 4 = 4294967296 ∧ debitWideBound 3 4 ≠ debit 3 4 := by
  decide

-- Residual assumption recorded for 2.4-15: reuse via the equivalence
-- lemmata presumes the transformations are the ONLY edits - any further
-- change to the guard, the tag or the subtraction direction voids the
-- equivalence, and the study conservatively reports no reuse without a
-- kernel-checked lemma.
end VialCheckStudy.E11
