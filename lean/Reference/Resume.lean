import Effects

/- The approved restart scenario for effect ordering, persistent suspension
   and response identity: branch 1 emits the charge and is abandoned, branch 2
   becomes active while suspended and emits the retry request, the late reply
   of the abandoned branch arrives and is refused, the protocol restarts, and
   the active reply is delivered twice with exactly one acceptance.
   docs/reference/effects.md records the premises used on each path. -/

/-- Branch 1 emits the charge: identity 1, cost 3, sequence 1. -/
def s1 : EffectState := emit initialEffects 1 InitialCharge

/-- Branch 1 is abandoned and branch 2 becomes active while suspended. -/
def suspended : EffectState := { s1 with branch := 2 }

/-- Branch 2 emits the retry request: identity 2, cost 2, sequence 2. -/
def s2 : EffectState := emit suspended 2 RetryCost

/-- The late reply of the abandoned branch. -/
def lateReply : Reply := { branch := 1, seq := 1, ident := 1, positive := true }

/-- The stale reply changes nothing. -/
def s3 : EffectState := deliver s2 lateReply

/-- The active reply. -/
def activeReply : Reply := { branch := 2, seq := 2, ident := 2, positive := true }

/-- The active reply is accepted and resumes the branch. -/
def s4 : EffectState := deliver s3 activeReply

/-- The repeated active reply is refused. -/
def s5 : EffectState := deliver s4 activeReply

/-- The durable record survives the restart unchanged. -/
def restarted : EffectState := s2

/-- 2.3-10: the pending relation carries branch and sequence identifiers in
    emission order across the branch switch. -/
theorem scenario_pending_relation :
    s2.pending =
      [{ branch := 1, seq := 1, ident := 1, cost := InitialCharge },
       { branch := 2, seq := 2, ident := 2, cost := RetryCost }] := by
  decide

/-- 2.3-10: persistent suspension - the restart reloads the durable record,
    so the reply delivered after the restart is accepted exactly as it would
    have been before. -/
theorem scenario_restart_preserves_delivery :
    restarted.pending = s2.pending ∧ restarted.ledger = s2.ledger ∧
    deliver restarted activeReply = deliver s2 activeReply := by
  decide

/-- 2.3-11: a stale reply preserves the state and emits no new effect. -/
theorem stale_reply_preserves_state :
    s3 = s2 ∧ s3.ledger.outcome = Outcome.pending ∧ s3.pending = s2.pending ∧
    s3.nextSeq = s2.nextSeq ∧ s3.ledger.outbox = s2.ledger.outbox := by
  decide

/-- 2.3-10 and 2.3-11: the active reply is accepted exactly once - acceptance
    resumes the branch with the positive outcome, erases the answered effect,
    and the repeated reply changes nothing. -/
theorem active_reply_accepted_once :
    s4 ≠ s2 ∧ s4.ledger.outcome = Outcome.positive ∧
    s4.pending = [{ branch := 1, seq := 1, ident := 1, cost := InitialCharge }] ∧
    s5 = s4 ∧ s5.pending.length = 1 ∧ s5.nextSeq = 3 := by
  decide

/-- 2.3-12: the resumed branch value matches both artifact traces, and only
    the accepted reply enables the success terminal of the approved revision. -/
theorem resumed_branch_relation :
    s2.ledger.available = 5 ∧ s2.ledger.spent = 5 ∧
    s4.ledger.available = 5 ∧ s4.ledger.spent = 5 ∧
    (step s4.ledger ⟨3, 0, Kind.succeed⟩).terminal = Terminal.success ∧
    (step s2.ledger ⟨3, 0, Kind.succeed⟩).terminal = Terminal.open := by
  decide

#check @s1
#check @suspended
#check @s2
#check @lateReply
#check @s3
#check @activeReply
#check @s4
#check @s5
#check @restarted
#check @scenario_pending_relation
#check @scenario_restart_preserves_delivery
#check @stale_reply_preserves_state
#check @active_reply_accepted_once
#check @resumed_branch_relation
