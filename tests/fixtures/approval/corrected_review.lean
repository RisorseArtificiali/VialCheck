-- Example: rollback with no refund preserves state 7.
example : rollbackPreservesState 7 7 0 := by
  simp [rollbackPreservesState]

-- Edge case: a positive refund is rejected even when the state is equal.
example : ¬ rollbackPreservesState 7 7 2 := by
  simp [rollbackPreservesState]

-- Vacuity: state 3 witnesses the boundary precondition.
example : boundaryPrecondition 3 3 := by
  constructor <;> decide
