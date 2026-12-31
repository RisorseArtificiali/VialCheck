def rollbackPreservesState (before after refund : Nat) : Prop :=
  after = before ∧ refund = 0

def boundaryPrecondition (state boundary : Nat) : Prop :=
  state ≥ boundary ∧ state ≤ boundary

def oldRefund (before _after refund : Nat) : Prop :=
  before > 0 ∧ refund > 0

example : boundaryPrecondition 10 10 := by
  constructor <;> decide

example : rollbackPreservesState 10 10 0 := by
  simp [rollbackPreservesState]

example : ¬ (oldRefund 10 10 1 ∧ rollbackPreservesState 10 10 1) := by
  simp [oldRefund, rollbackPreservesState]
