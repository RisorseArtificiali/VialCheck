theorem debit_projection : debitOrder := by
  intro available cost
  exact propext Iff.rfl

theorem rollback_projection : rollbackKeeps := by
  intro available
  rfl
