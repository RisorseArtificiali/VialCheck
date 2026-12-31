-- Intentionally weak: any positive refund is admitted.
def weakRollbackAdmitsRefund (state refund : Nat) : Prop :=
  state > 0 ∧ refund > 0

-- Intentionally contradictory bounds: no Nat satisfies both.
def weakBoundaryPrecondition (state : Nat) : Prop :=
  state ≥ 10 ∧ state ≤ 5
