import Rollback

-- Targeted control 2.3-08: a restored branch that accepts a duplicate
-- emission identity must fail the remaining-budget property. The approved
-- revision refuses the seeded duplicate of identity 1 (freshness guard) and
-- keeps available = 7; this mutation charges again.
def duplicateStep (s : LedgerState) (r : Request) : LedgerState :=
  if s.terminal = Terminal.open then
    match r.kind with
    | Kind.charge | Kind.retry =>
      if r.cost ≤ s.available then
        { s with available := s.available - r.cost, spent := s.spent + r.cost,
                 highest := r.ident, outbox := s.outbox ++ [r.ident] }
      else s
    | _ => step s r
  else s

example : (duplicateStep restored.state ⟨1, InitialCharge, Kind.charge⟩).available = 7 := by decide
example : (duplicateStep restored.state ⟨1, InitialCharge, Kind.charge⟩).spent = 3 := by decide
