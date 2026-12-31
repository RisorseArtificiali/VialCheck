import Resume

-- Targeted control 2.3-11: an emitter that orders its pending relation out of
-- emission order must fail the ordered-effects property. The approved
-- revision appends every pending effect, so the sequences read in emission
-- order; this mutation prepends the newest effect.
def reorderEmit (s : EffectState) (ident cost : Nat) : EffectState :=
  if s.ledger.terminal = Terminal.open ∧ s.ledger.highest < ident ∧ cost ≤ s.ledger.available then
    { ledger := step s.ledger ⟨ident, cost, Kind.charge⟩
      branch := s.branch
      nextSeq := s.nextSeq + 1
      pending := { branch := s.branch, seq := s.nextSeq, ident := ident, cost := cost } :: s.pending }
  else s

example :
    (reorderEmit (reorderEmit initialEffects 1 InitialCharge) 2 RetryCost).pending =
      [{ branch := 1, seq := 1, ident := 1, cost := 3 },
       { branch := 2, seq := 2, ident := 2, cost := 2 }] := by decide
