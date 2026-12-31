/-
E8 study: executable Lean model of the public toy ledger, used to replay
candidate assignments produced by an external solver. The model declares the
input domain as preconditions and returns `none` outside it, so an
assignment outside the input domain cannot refute a property: it is not
applicable. `replayDebitViolation` and `replayRefundViolation` recheck both
the precondition and the violated obligation on concrete values with
`decide`. A replay that evaluates `true` is a reproduced in-domain
violation; the solver's raw output alone never is. External proof
reconstruction from solver output is out of scope for this study.
-/
namespace VialCheckStudy.E8

structure Ledger where
  available : Nat
  consumed : Nat

/-- A valid debit withdraws `amount` from `available` and adds it to
`consumed`. Out of the input domain (`amount` exceeds the initial limit)
the transition does not exist. -/
def validDebit (pre : Ledger) (amount : Nat) : Option Ledger :=
  if amount ≤ pre.available then
    some { available := pre.available - amount, consumed := pre.consumed + amount }
  else none

/-- Seeded defect: the refund credits one unit more than it withdraws,
inflating the ledger total. -/
def faultyRefund (pre : Ledger) (amount : Nat) : Option Ledger :=
  if amount ≤ pre.consumed then
    some { available := pre.available + amount + 1, consumed := pre.consumed - amount }
  else none

/-- The debit obligation: within the input domain the post state conserves
the ledger total and does not decrease `consumed`. An out-of-domain
assignment yields `false` by construction: it cannot refute the property. -/
def replayDebitViolation (preAvailable preConsumed amount : Nat) : Bool :=
  match validDebit ⟨preAvailable, preConsumed⟩ amount with
  | none => false
  | some post =>
    !(post.available + post.consumed == preAvailable + preConsumed
      && post.consumed ≥ preConsumed)

/-- The refund obligation: within the input domain the post state conserves
the ledger total. -/
def replayRefundViolation (preAvailable preConsumed amount : Nat) : Bool :=
  match faultyRefund ⟨preAvailable, preConsumed⟩ amount with
  | none => false
  | some post => !(post.available + post.consumed == preAvailable + preConsumed)

end VialCheckStudy.E8
