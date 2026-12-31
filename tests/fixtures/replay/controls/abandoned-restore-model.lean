import Rollback

-- Targeted control 2.3-08: a branch restore that re-includes the abandoned
-- request's charge must fail the restored-state property even when the
-- cancellation failed. The approved revision keeps the restored state at the
-- checkpoint (spent = 3, outbox = [1]) and only records identity 2 as
-- abandoned; this mutation charges it again and re-emits it.
def abandonedRestore (s : LedgerState) (abandoned : List Nat) : LedgerState :=
  { s with available := s.available - RetryCost, spent := s.spent + RetryCost,
           outbox := s.outbox ++ abandoned }

example : restored.cancelFailed = true := by decide

example : (abandonedRestore restored.state restored.abandoned).spent = 3 := by decide
example : (abandonedRestore restored.state restored.abandoned).outbox = [1] := by decide
