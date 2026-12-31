import Ledger

-- Targeted control 2.3-05: a retransmission that charges again must fail the
-- remaining-budget property. The approved model keeps available = 7 after the
-- initial charge because a retransmission retains its identity and its cost.
def doubleChargeStep (s : LedgerState) (r : Request) : LedgerState :=
  if s.terminal = Terminal.open then
    match r.kind with
    | Kind.retransmit =>
      if InitialCharge ≤ s.available then
        { s with available := s.available - InitialCharge, spent := s.spent + InitialCharge }
      else s
    | _ => step s r
  else s

example : (doubleChargeStep afterCharge ⟨1, InitialCharge, Kind.retransmit⟩).available = 7 := by decide
example : (doubleChargeStep afterCharge ⟨1, InitialCharge, Kind.retransmit⟩).spent = 3 := by decide
