import Rollback

-- Targeted control 2.3-07: a reconstruction that reverses the recorded
-- charge must fail the kept-charge property. The approved revision keeps
-- spent = 3 across the restore; this mutation pays the charge back.
def refundRestore (s : LedgerState) : LedgerState :=
  { s with available := s.available + InitialCharge, spent := s.spent - InitialCharge }

example : (refundRestore restored.state).spent = 3 := by decide
example : (refundRestore restored.state).available = 7 := by decide
