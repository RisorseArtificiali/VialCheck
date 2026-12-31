import Ledger

-- Targeted control 2.3-05: a rollback that refunds the initial charge must
-- fail the kept-charge property. The approved model keeps spent = 5 and
-- available = 5 after retry and rollback; this mutation pays the charge back.
def refundStep (s : LedgerState) (r : Request) : LedgerState :=
  if s.terminal = Terminal.open then
    match r.kind with
    | Kind.rollback =>
      { s with terminal := Terminal.rejected, spent := s.spent - InitialCharge,
               available := s.available + InitialCharge }
    | _ => step s r
  else s

example : (refundStep afterRetry ⟨2, RetryCost, Kind.rollback⟩).spent = 5 := by decide
example : (refundStep afterRetry ⟨2, RetryCost, Kind.rollback⟩).available = 5 := by decide
