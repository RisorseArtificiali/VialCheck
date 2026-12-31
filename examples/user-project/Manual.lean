theorem candidate : successfulUpdate := by
  intro previous increment bound
  simp [update, bound]

theorem reject_overflow : rejectedUpdate := by
  intro previous increment overflow
  simp [update, Nat.not_le.mpr overflow]
