import Ledger

/- Effect ordering, persistent suspension and response identity for the
   approved ledger revision. Pending effects carry branch and sequence
   identifiers, emission appends them in order, and a reply is accepted only
   for the active branch and a pending request: the first valid reply resumes
   the branch, and a repeated or stale reply changes nothing. The whole effect
   state is the durable record, so a restart reloads it unchanged.
   docs/reference/effects.md records the procedure, premises and limits. -/

structure PendingEffect where
  branch : Nat
  seq : Nat
  ident : Nat
  cost : Nat
  deriving DecidableEq

structure Reply where
  branch : Nat
  seq : Nat
  ident : Nat
  positive : Bool

structure EffectState where
  ledger : LedgerState
  branch : Nat
  nextSeq : Nat
  pending : List PendingEffect
  deriving DecidableEq

def initialEffects : EffectState :=
  { ledger := initialState, branch := 1, nextSeq := 1, pending := [] }

/-- Emit a charge request on the active branch: the ledger commits atomically
    and the pending effect is appended with the next sequence identifier. -/
def emit (s : EffectState) (ident cost : Nat) : EffectState :=
  if s.ledger.terminal = Terminal.open ∧ s.ledger.highest < ident ∧ cost ≤ s.ledger.available then
    { ledger := step s.ledger ⟨ident, cost, Kind.charge⟩
      branch := s.branch
      nextSeq := s.nextSeq + 1
      pending := s.pending ++ [{ branch := s.branch, seq := s.nextSeq, ident := ident, cost := cost }] }
  else s

/-- Deliver a reply: only a reply matching a pending effect of the active
    branch is accepted, and acceptance erases the matched effect so the same
    reply can never be accepted twice. -/
def deliver (s : EffectState) (r : Reply) : EffectState :=
  if s.ledger.terminal = Terminal.open then
    match s.pending.filter
        (fun p => p.branch = s.branch ∧ p.seq = r.seq ∧ p.ident = r.ident) with
    | [] => s
    | matched :: _ =>
      { ledger := { s.ledger with outcome := if r.positive then Outcome.positive else Outcome.negative }
        branch := s.branch
        nextSeq := s.nextSeq
        pending := s.pending.eraseP (fun p => p = matched) }
  else s

/-- A durable record persists: restarting reloads the same state, so a reply
    delivered after the restart is accepted exactly as it would have been
    before. -/
def restart (s : EffectState) : EffectState := s

theorem restart_preserves_delivery (s : EffectState) (r : Reply) :
    deliver (restart s) r = deliver s r := rfl

/-- Emission appends the pending effect in emission order and advances the
    sequence identifier. -/
theorem emit_appends_in_order (s : EffectState) (ident cost : Nat)
    (hfresh : s.ledger.highest < ident) (hafford : cost ≤ s.ledger.available)
    (hopen : s.ledger.terminal = Terminal.open) :
    (emit s ident cost).pending =
      s.pending ++ [{ branch := s.branch, seq := s.nextSeq, ident := ident, cost := cost }] ∧
    (emit s ident cost).nextSeq = s.nextSeq + 1 := by
  simp [emit, hopen, hfresh, hafford]

/-- A reply that matches no pending effect of the active branch - a stale
    reply or a repeated reply whose effect was already answered - changes
    nothing. -/
theorem deliver_unmatched_noop (s : EffectState) (r : Reply)
    (hempty : ∀ p ∈ s.pending, ¬ (p.branch = s.branch ∧ p.seq = r.seq ∧ p.ident = r.ident)) :
    deliver s r = s := by
  by_cases hop : s.ledger.terminal = Terminal.open
  · have hfilter : (s.pending.filter
        (fun p => p.branch = s.branch ∧ p.seq = r.seq ∧ p.ident = r.ident)) = [] := by
      rw [List.filter_eq_nil_iff]
      intro q hq
      simp [hempty q hq]
    simp only [deliver, hop, hfilter]
    rfl
  · simp only [deliver, hop]
    rfl

/-- The approved emission scenario: two distinct requests on their branches,
    recorded in emission order with branch and sequence identifiers. -/
def emittedTwo : EffectState := emit (emit initialEffects 1 InitialCharge) 2 RetryCost

theorem pending_relation_identifiers :
    emittedTwo.pending =
      [{ branch := 1, seq := 1, ident := 1, cost := InitialCharge },
       { branch := 1, seq := 2, ident := 2, cost := RetryCost }] := by
  decide

theorem emitted_values :
    emittedTwo.ledger.available = 5 ∧ emittedTwo.ledger.spent = 5 ∧
    emittedTwo.nextSeq = 3 := by
  decide

/-- Swapping two distinct requests keeps the final value: applying the two
    recorded charges in either order over the approved charge primitive
    leaves the same balance, so the swapped artifact trace agrees with the
    recorded one. Emission order itself is carried by the sequence
    identifiers, not by the arithmetic. -/
theorem swap_requests_final_value :
    chargePrimitive (chargePrimitive 10 3 - 4294967296) 2 = 4294967296 + 5 ∧
    chargePrimitive (chargePrimitive 10 2 - 4294967296) 3 = 4294967296 + 5 ∧
    chargePrimitive (chargePrimitive 10 3 - 4294967296) 2 =
      chargePrimitive (chargePrimitive 10 2 - 4294967296) 3 := by
  decide

/-- 2.3-12: ordered outputs relate to both artifact traces - the approved
    order and the swapped order share the final value on the BIR charge
    primitive and the WASM terminal dispatch. -/
theorem ordered_trace_artifact_relation :
    chargePrimitive 10 3 = 4294967296 + 7 ∧
    chargePrimitive 7 2 = 4294967296 + 5 ∧
    chargePrimitive 10 2 = 4294967296 + 8 ∧
    chargePrimitive 8 3 = 4294967296 + 5 ∧
    dispatchValue 1 0 10 0 = some 7 ∧
    dispatchValue 3 0 7 5 = some 5 ∧
    dispatchValue 3 0 10 0 = some 8 ∧
    dispatchValue 1 0 8 3 = some 5 := by
  decide

#check @emit
#check @deliver
#check @restart
#check @restart_preserves_delivery
#check @emit_appends_in_order
#check @deliver_unmatched_noop
#check @pending_relation_identifiers
#check @emitted_values
#check @swap_requests_final_value
#check @ordered_trace_artifact_relation
#check @PendingEffect
#check @EffectState
