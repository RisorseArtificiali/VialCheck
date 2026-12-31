import Effects

-- Targeted control 2.3-13 and 2.3-15: a retry of zero cost violates the
-- positive-cost premise, so the ranking measure no longer strictly increases
-- and emissions are no longer bounded by the budget. The approved revision
-- charges the positive RetryCost on every retry cycle.
def zeroCostEmit (s : EffectState) (ident : Nat) : EffectState := emit s ident 0

example :
    (zeroCostEmit initialEffects 1).ledger.spent <
      (zeroCostEmit (zeroCostEmit initialEffects 1) 2).ledger.spent := by decide

example : 0 < RetryCost ∧
    (zeroCostEmit initialEffects 1).ledger.spent <
      (zeroCostEmit (zeroCostEmit initialEffects 1) 2).ledger.spent := by decide
