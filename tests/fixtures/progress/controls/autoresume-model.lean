import Progress

-- Targeted control 2.3-14: progress without any reply or timeout exposes the
-- missing environmental premise. The approved revision keeps the suspended
-- outcome pending until a fair reply or timeout arrives; this mutation
-- resumes the branch on its own.
def autoResume (s : EffectState) : EffectState :=
  { s with ledger := { s.ledger with outcome := Outcome.positive } }

example : (autoResume s2).ledger.outcome = Outcome.pending := by decide
example : enabled (autoResume s2) ∧ (autoResume s2).ledger.outcome = Outcome.pending := by decide
