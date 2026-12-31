-- Example: the weak proposal admits refund 2 at state 7.
example : weakRollbackAdmitsRefund 7 2 := by
  constructor <;> decide

-- Edge case: the weak proposal rejects state zero.
example : ¬ weakRollbackAdmitsRefund 0 2 := by
  simp [weakRollbackAdmitsRefund]

-- Vacuity: no natural-number state satisfies the weak boundary.
example (state : Nat) : ¬ weakBoundaryPrecondition state := by
  intro h
  unfold weakBoundaryPrecondition at h
  omega
