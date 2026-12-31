import Progress

-- Targeted control 2.3-14: an endless rollback sequence without progress
-- falls outside the declared domain, because the approved rollback is
-- terminal and absorbing. This mutation reopens the rejected terminal, so
-- rollbacks can repeat forever with no measure movement.
def reopenRollback (s : LedgerState) : LedgerState :=
  { s with terminal := Terminal.open }

example : (reopenRollback (reopenRollback (reopenRollback afterRollback))).terminal = Terminal.rejected := by decide
