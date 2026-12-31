/-
E11 study: the fresh-proof comparison target. Proving the renamed and
commuted variants AFRESH - restating and reproving the property for each
transformed definition from scratch, with no reference to the original
proof - is the effort baseline the equivalence route is measured against.
Each fresh proof below restates the full specification for its variant.
-/

namespace VialCheckStudy.E11Fresh

def SUCCESS_TAG : Nat := 4294967296

def debit (available cost : Nat) : Nat :=
  if cost ≤ available then SUCCESS_TAG + (available - cost) else available

def debitRenamed (balance spend : Nat) : Nat :=
  if spend ≤ balance then SUCCESS_TAG + (balance - spend) else balance

def debitCommuted (available cost : Nat) : Nat :=
  if cost ≤ available then (available - cost) + SUCCESS_TAG else available

/-- The fresh statement for the renamed variant: the full two-case
specification, reproved without the original proof. -/
theorem freshRenamed (balance spend : Nat) :
    (spend ≤ balance ∧ debitRenamed balance spend = SUCCESS_TAG + (balance - spend))
    ∨ (spend > balance ∧ debitRenamed balance spend = balance) := by
  by_cases h : spend ≤ balance
  · exact Or.inl ⟨h, by simp [debitRenamed, h]⟩
  · exact Or.inr ⟨Nat.not_le.mp h, by simp [debitRenamed, h]⟩

/-- The fresh statement for the commuted variant. -/
theorem freshCommuted (available cost : Nat) :
    (cost ≤ available ∧ debitCommuted available cost = SUCCESS_TAG + (available - cost))
    ∨ (cost > available ∧ debitCommuted available cost = available) := by
  by_cases h : cost ≤ available
  · refine Or.inl ⟨h, ?_⟩
    simp [debitCommuted, h, Nat.add_comm]
  · exact Or.inr ⟨Nat.not_le.mp h, by simp [debitCommuted, h]⟩

end VialCheckStudy.E11Fresh
