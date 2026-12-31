-- Example: A total of 7 with an increment of 3 produces total 10 and one write request.
example : update 7 3 = (10, 1) := by decide

-- Edge case: A request above the unsigned limit preserves the previous total and produces no write request.
example : update 4294967295 3 = (4294967295, 0) := by decide

-- Vacuity: A zero increment at the maximum total satisfies the success precondition.
example : 4294967295 + 0 ≤ maximum := by decide

example : successfulUpdate := by
  intro previous increment bound
  simp [update, bound]

example : rejectedUpdate := by
  intro previous increment overflow
  simp [update, Nat.not_le.mpr overflow]
