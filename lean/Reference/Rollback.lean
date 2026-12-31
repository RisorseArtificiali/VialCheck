import History

/- Branch restore safety for the reference ledger revision. The restored
   branch holds the reconstructed checkpoint state unchanged whether the
   cancellation of an abandoned request fails or succeeds; abandoned
   identities stay recorded for audit and are never re-emitted, and no
   recorded charge is reversed. docs/reference/replay.md records the
   assumptions used on each path. -/

structure RestoredBranch where
  state : LedgerState
  abandoned : List Nat
  cancelFailed : Bool
  deriving DecidableEq

/-- Restore the branch from the recorded checkpoint prefix: the state is the
    reconstruction of the committed prefix, the abandoned identities are
    retained, and the cancellation outcome is recorded without touching the
    state. -/
def branchFrom (h : ProtocolHistory) (n : Nat) (cancelFailed : Bool) : Option RestoredBranch :=
  match reconstruct (h.committed.take n) with
  | some state => some { state := state, abandoned := h.abandoned, cancelFailed := cancelFailed }
  | none => none

theorem branch_from_construction (h : ProtocolHistory) (n : Nat) (c : Bool)
    (hrec : reconstruct (h.committed.take n) = some s) :
    branchFrom h n c = some { state := s, abandoned := h.abandoned, cancelFailed := c } := by
  unfold branchFrom
  rw [hrec]

/-- 2.3-08: the restored branch state does not depend on the cancellation
    outcome, so a failed cancellation leaves the restore safe. -/
theorem branch_state_ignores_cancellation (h : ProtocolHistory) (n : Nat) :
    (branchFrom h n true).map RestoredBranch.state =
      (branchFrom h n false).map RestoredBranch.state := by
  unfold branchFrom
  cases hr : reconstruct (h.committed.take n) <;> simp

/-- The approved branch: restore from the one-charge checkpoint, identity 2
    abandoned, cancellation failed. -/
def restored : RestoredBranch :=
  { state := afterCharge, abandoned := [2], cancelFailed := true }

theorem scenario_branch :
    branchFrom checkpointHistory 1 true = some restored := by
  decide

theorem scenario_restore_independent_of_cancellation :
    ((branchFrom checkpointHistory 1 false).getD restored).state = restored.state := by
  decide

/-- 2.3-07 and 2.3-08 restored-branch safety: the checkpoint state exactly
    (seven available, three spent, one recorded emission), the abandoned
    identity retained for audit, the cancellation failed. -/
theorem restored_branch_safety :
    restored.state.available = 7 ∧ restored.state.spent = 3 ∧
    restored.state.outbox = [1] ∧ restored.abandoned = [2] ∧
    restored.cancelFailed = true := by
  decide

/-- No abandoned identity is re-emitted on the restored branch. -/
theorem abandoned_not_reemitted :
    ∀ i ∈ restored.abandoned, i ∉ restored.state.outbox := by
  decide

/-- A duplicate emission seeded on the restored branch is refused by the
    freshness guard: the identity is not fresh, so the state is unchanged. -/
theorem duplicate_refused :
    step restored.state ⟨1, InitialCharge, Kind.charge⟩ = restored.state := by
  decide

/-- The approved continuation on the restored branch: the positive reply and
    the retry use the fresh identity 3; the abandoned identity is never
    used, the charges stay monotonic and the branch reaches the rejected
    terminal with the recorded history preserved. -/
def continuedAfterReply : LedgerState := step restored.state ⟨2, 0, Kind.replyPositive⟩

def continuedAfterRetry : LedgerState := step continuedAfterReply ⟨3, RetryCost, Kind.retry⟩

def continuedAfterRollback : LedgerState := step continuedAfterRetry ⟨3, 0, Kind.rollback⟩

theorem restored_continuation :
    continuedAfterRollback.available = 5 ∧ continuedAfterRollback.spent = 5 ∧
    continuedAfterRollback.terminal = Terminal.rejected ∧
    continuedAfterRollback.outbox = [1, 3] ∧
    2 ∉ continuedAfterRollback.outbox := by
  decide

/-- 2.3-09: the checkpoint and restored-branch balances match both artifact
    paths - the BIR charge primitive and the WASM terminal dispatch. -/
theorem restored_artifact_relation :
    chargePrimitive 10 3 = 4294967296 + restored.state.available ∧
    dispatchValue 1 0 10 0 = some restored.state.available ∧
    dispatchValue 2 0 7 3 = some restored.state.available ∧
    dispatchValue 3 0 7 5 = some 5 ∧
    dispatchValue 6 0 5 5 = some 5 := by
  decide

#check @branchFrom
#check @branch_from_construction
#check @branch_state_ignores_cancellation
#check @scenario_branch
#check @scenario_restore_independent_of_cancellation
#check @restored_branch_safety
#check @abandoned_not_reemitted
#check @duplicate_refused
#check @restored_continuation
#check @restored_artifact_relation
#check @restored
