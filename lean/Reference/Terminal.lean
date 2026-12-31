import Ledger

/- Terminal safety and the audit record for the reference ledger revision.
   The acceptance entry point tests/acceptance/ledger/verify.sh elaborates
   this file, captures the recorded theorem types into the audit and runs the
   mutated-model controls. docs/reference/ledger.md describes the procedure,
   the exact scenario and the limits. -/

/-- 2.3-04 absorbing terminals: a step from a terminal state is absorbed. -/
theorem step_absorbing (s : LedgerState) (r : Request)
    (hopen : s.terminal ≠ Terminal.open) :
    step s r = s := by
  simp [step, hopen]

/-- Success absorbs every later request. -/
theorem absorbing_success (s : LedgerState) (r : Request)
    (h : s.terminal = Terminal.success) :
    step s r = s :=
  step_absorbing s r (by rw [h]; decide)

/-- Rejection absorbs every later request. -/
theorem absorbing_rejected (s : LedgerState) (r : Request)
    (h : s.terminal = Terminal.rejected) :
    step s r = s :=
  step_absorbing s r (by rw [h]; decide)

/-- The success terminal absorbs every kind of request. -/
theorem success_absorbs_every_request :
    step afterSuccess ⟨3, InitialCharge, Kind.charge⟩ = afterSuccess ∧
    step afterSuccess ⟨3, InitialCharge, Kind.retransmit⟩ = afterSuccess ∧
    step afterSuccess ⟨3, RetryCost, Kind.retry⟩ = afterSuccess ∧
    step afterSuccess ⟨3, 0, Kind.replyPositive⟩ = afterSuccess ∧
    step afterSuccess ⟨3, 0, Kind.replyNegative⟩ = afterSuccess ∧
    step afterSuccess ⟨3, 0, Kind.rollback⟩ = afterSuccess ∧
    step afterSuccess ⟨3, 0, Kind.succeed⟩ = afterSuccess := by
  decide

/-- The rejected terminal absorbs every kind of request. -/
theorem rejected_absorbs_every_request :
    step afterRollback ⟨3, InitialCharge, Kind.charge⟩ = afterRollback ∧
    step afterRollback ⟨3, InitialCharge, Kind.retransmit⟩ = afterRollback ∧
    step afterRollback ⟨3, RetryCost, Kind.retry⟩ = afterRollback ∧
    step afterRollback ⟨3, 0, Kind.replyPositive⟩ = afterRollback ∧
    step afterRollback ⟨3, 0, Kind.replyNegative⟩ = afterRollback ∧
    step afterRollback ⟨3, 0, Kind.rollback⟩ = afterRollback ∧
    step afterRollback ⟨3, 0, Kind.succeed⟩ = afterRollback := by
  decide

/-- 2.3-06 arithmetic bounds for both scenario endpoints. -/
theorem scenario_bounds :
    afterRetransmit.available + afterRetransmit.spent = Budget ∧
    afterRollback.available + afterRollback.spent = Budget ∧
    afterRollback.spent ≤ Budget ∧ afterRollback.available ≤ Budget ∧
    afterSuccess.available + afterSuccess.spent = Budget := by
  decide

/-- 2.3-06 rollback preserves the audited emission history and the identity
    watermark invariant. -/
theorem rollback_preserves_history :
    afterRollback.outbox = [1, 2] ∧
    ∀ e ∈ afterRollback.outbox, e ≤ afterRollback.highest := by
  decide

-- Exact theorem types of the approved revision, recorded for the audit.

#check @step_conserves
#check @step_monotonic
#check @emission_atomic
#check @retry_charges
#check @fresh_not_in_outbox
#check @outbox_below_highest
#check @step_outbox_grows
#check @success_needs_positive
#check @step_preserves_bounds
#check @retransmission_keeps_seven
#check @rollback_keeps_five
#check @success_refused_without_reply
#check @negative_reply_cannot_succeed
#check @success_path
#check @bir_charge_relation
#check @wasm_dispatch_relation
#check @step_absorbing
#check @absorbing_success
#check @absorbing_rejected
#check @success_absorbs_every_request
#check @rejected_absorbs_every_request
#check @scenario_bounds
#check @rollback_preserves_history
#check @chargePrimitive
#check @dispatchValue
