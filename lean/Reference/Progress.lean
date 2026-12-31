import Resume

/- Conditional progress for the approved ledger revision. Progress is
   conditional on explicit environmental premises: a pending effect of the
   active branch eventually receives a reply or a timeout, and the timeout
   retries with the positive retry cost. The stalled counter-trace removes
   both and exposes the missing premise. docs/reference/progress.md links
   each premise to its property, bound and negative example. -/

/-- A state is enabled when the protocol is open and a pending effect awaits
    a reply or a timeout. -/
def enabled (s : EffectState) : Prop :=
  s.pending ≠ [] ∧ s.ledger.terminal = Terminal.open

/-- The environmental timeout: the active branch retries the oldest pending
    request with a fresh identity and the positive retry cost. -/
def timeoutRetry (s : EffectState) : EffectState :=
  match s.pending.filter (fun p => decide (p.branch = s.branch)) with
  | [] => s
  | _ :: _ => emit s (s.ledger.highest + 1) RetryCost

/-- PREMISE (reply): a reply matching a pending effect of the active branch
    resumes the branch in one environmental event. -/
theorem progress_by_reply (s : EffectState) (r : Reply)
    (hopen : s.ledger.terminal = Terminal.open)
    (hmatch : ∃ p ∈ s.pending, p.branch = s.branch ∧ p.seq = r.seq ∧ p.ident = r.ident) :
    (deliver s r).ledger.outcome = if r.positive then Outcome.positive else Outcome.negative := by
  unfold deliver
  obtain ⟨p, hpin, hpbranch, hpseq, hpident⟩ := hmatch
  have hmem : p ∈ s.pending.filter
      (fun q => q.branch = s.branch ∧ q.seq = r.seq ∧ q.ident = r.ident) :=
    List.mem_filter.2 ⟨hpin, by simp [hpbranch, hpseq, hpident]⟩
  simp only [hopen]
  cases hfilter : s.pending.filter
      (fun q => q.branch = s.branch ∧ q.seq = r.seq ∧ q.ident = r.ident) with
  | nil => rw [hfilter] at hmem; exact absurd hmem (by simp)
  | cons matched tail => rfl

/-- PREMISE (timeout): a fair timeout retries the oldest pending request of
    the active branch with the positive retry cost: the balance measure
    decreases, the spent total rises, and the sequence watermark advances. -/
theorem progress_by_timeout (s : EffectState)
    (hactive : ∃ p ∈ s.pending, p.branch = s.branch)
    (hopen : s.ledger.terminal = Terminal.open)
    (hafford : RetryCost ≤ s.ledger.available) :
    (timeoutRetry s).ledger.available = s.ledger.available - RetryCost ∧
    (timeoutRetry s).ledger.spent = s.ledger.spent + RetryCost ∧
    (timeoutRetry s).nextSeq = s.nextSeq + 1 := by
  obtain ⟨p, hpin, hpbranch⟩ := hactive
  have hmem : p ∈ (s.pending.filter (fun q => decide (q.branch = s.branch))) := by
    simp [List.mem_filter, hpbranch, hpin]
  cases hfilter : (s.pending.filter (fun q => decide (q.branch = s.branch))) with
  | nil => rw [hfilter] at hmem; exact absurd hmem (by simp)
  | cons oldest rest =>
    have hfresh : s.ledger.highest < s.ledger.highest + 1 := by omega
    simp only [timeoutRetry, hfilter]
    simp [emit, step, hopen, hfresh, hafford]

/-- The stalled trace step: a stale delivery of the abandoned-branch reply. -/
def staleStep (s : EffectState) : EffectState := deliver s lateReply

/-- The stalled trace: n consecutive stale deliveries. -/
def iterateStale : Nat → EffectState → EffectState
  | 0, s => s
  | k + 1, s => iterateStale k (staleStep s)

/-- COUNTER-TRACE (2.3-14): a trace with neither a valid reply nor a timeout -
    here, endless deliveries of the abandoned-branch reply - makes no
    progress: the outcome stays pending forever and the state stays enabled.
    The violated environmental premise is fairness. -/
theorem stale_step_noop : staleStep s2 = s2 := by decide

theorem stalled_trace_exposes_premise (n : Nat) :
    iterateStale n s2 = s2 ∧
    (iterateStale n s2).ledger.outcome = Outcome.pending ∧
    enabled (iterateStale n s2) := by
  have hist : ∀ k : Nat, iterateStale k s2 = s2 := by
    intro k
    induction k with
    | zero => rfl
    | succ k ih =>
      show iterateStale k (staleStep s2) = s2
      rw [stale_step_noop]
      exact ih
  constructor
  · exact hist n
  · constructor
    · rw [hist n]
      decide
    · unfold enabled
      rw [hist n]
      constructor
      · decide
      · decide

/-- The approved rollback domain (2.3-14): rollback is terminal and
    absorbing, so an endless rollback sequence without progress is impossible
    in this domain; a reopening trace falls outside it (see the
    endless-rollback-model control). -/
theorem rollback_domain_absorbing :
    (step afterRollback ⟨3, RetryCost, Kind.retry⟩ = afterRollback) ∧
    (step afterRollback ⟨3, 0, Kind.replyPositive⟩ = afterRollback) ∧
    (step afterRollback ⟨3, 0, Kind.rollback⟩ = afterRollback) ∧
    afterRollback.terminal = Terminal.rejected := by
  decide

/-- The approved scenario enables progress: the suspended state carries two
    pending effects across the branch switch, the stale reply of branch 1 is
    refused, and the active reply resolves the branch. -/
theorem scenario_enabled_progress :
    enabled s2 ∧
    enabled s3 ∧
    s3 = s2 ∧
    (deliver s2 activeReply).ledger.outcome = Outcome.positive ∧
    (deliver s2 activeReply).pending.length = 1 := by
  unfold enabled
  decide

#check @enabled
#check @timeoutRetry
#check @progress_by_reply
#check @progress_by_timeout
#check @staleStep
#check @stale_step_noop
#check @stalled_trace_exposes_premise
#check @rollback_domain_absorbing
#check @scenario_enabled_progress
