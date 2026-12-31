/- The reference ledger projection for one approved revision.
   docs/reference/ledger.md records the scenario (budget 10, initial charge 3,
   retry cost 2), the limits and the acceptance procedure. A retransmission
   retains its identity and its cost, every charge is an atomic emission of
   balance, spent total and outbox entry, success needs a positive reply, and
   terminal states absorb every later request. -/

def Budget : Nat := 10

def InitialCharge : Nat := 3

def RetryCost : Nat := 2

inductive Kind where
  | charge | retransmit | retry | replyPositive | replyNegative | rollback | succeed
  deriving DecidableEq

inductive Outcome where
  | pending | positive | negative
  deriving DecidableEq

inductive Terminal where
  | open | success | rejected
  deriving DecidableEq

structure Request where
  ident : Nat
  cost : Nat
  kind : Kind

structure LedgerState where
  available : Nat
  spent : Nat
  outcome : Outcome
  highest : Nat
  outbox : List Nat
  terminal : Terminal
  deriving DecidableEq

def initialState : LedgerState :=
  { available := Budget, spent := 0, outcome := Outcome.pending, highest := 0,
    outbox := [], terminal := Terminal.open }

/-- One protocol step. A request the approved revision does not allow leaves
    the state unchanged, and a step from a terminal state is absorbed. -/
def step (s : LedgerState) (r : Request) : LedgerState :=
  if s.terminal = Terminal.open then
    match r.kind with
    | Kind.charge | Kind.retry =>
      if s.highest < r.ident ∧ r.cost ≤ s.available then
        { s with available := s.available - r.cost, spent := s.spent + r.cost,
                 highest := r.ident, outbox := s.outbox ++ [r.ident] }
      else s
    | Kind.retransmit => s
    | Kind.replyPositive => { s with outcome := Outcome.positive }
    | Kind.replyNegative => { s with outcome := Outcome.negative }
    | Kind.rollback => { s with terminal := Terminal.rejected }
    | Kind.succeed =>
      if s.outcome = Outcome.positive then { s with terminal := Terminal.success } else s
  else s

/-- The approved scenario: charge, retransmission, positive reply, retry,
    rollback. -/
def afterCharge : LedgerState := step initialState ⟨1, InitialCharge, Kind.charge⟩

def afterRetransmit : LedgerState := step afterCharge ⟨1, InitialCharge, Kind.retransmit⟩

def afterPositive : LedgerState := step afterRetransmit ⟨1, 0, Kind.replyPositive⟩

def afterRetry : LedgerState := step afterPositive ⟨2, RetryCost, Kind.retry⟩

def afterRollback : LedgerState := step afterRetry ⟨2, RetryCost, Kind.rollback⟩

/-- The approved success scenario: charge, positive reply, success. -/
def afterCharge2 : LedgerState := step initialState ⟨1, InitialCharge, Kind.charge⟩

def afterPositive2 : LedgerState := step afterCharge2 ⟨1, 0, Kind.replyPositive⟩

def afterSuccess : LedgerState := step afterPositive2 ⟨2, 0, Kind.succeed⟩

/-- The approved refusal scenario: a success attempt without a positive reply. -/
def refusedSuccess : LedgerState := step afterCharge2 ⟨2, 0, Kind.succeed⟩

/-- The emission step shape for a charge or a fresh retry. -/
theorem emission_step (s : LedgerState) (r : Request)
    (hopen : s.terminal = Terminal.open)
    (hkind : r.kind = Kind.charge ∨ r.kind = Kind.retry)
    (hfresh : s.highest < r.ident) (hafford : r.cost ≤ s.available) :
    step s r = { available := s.available - r.cost, spent := s.spent + r.cost,
                 outcome := s.outcome, highest := r.ident,
                 outbox := s.outbox ++ [r.ident], terminal := s.terminal } := by
  rcases hkind with hkind | hkind
  · simp [step, hopen, hfresh, hafford, hkind]
  · simp [step, hopen, hfresh, hafford, hkind]

/-- 2.3-04 conservation: every step keeps the budget split into the available
    balance and the spent total. -/
theorem step_conserves (s : LedgerState) (r : Request) :
    (step s r).available + (step s r).spent = s.available + s.spent := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inl hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inr hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retransmit => simp [step, hopen, hkind]
    | replyPositive => simp [step, hopen, hkind]
    | replyNegative => simp [step, hopen, hkind]
    | rollback => simp [step, hopen, hkind]
    | succeed =>
      by_cases hpos : s.outcome = Outcome.positive
      · simp [step, hopen, hkind, hpos]
      · simp [step, hopen, hkind, hpos]
  · simp [step, hopen]

/-- 2.3-04 monotonic spending: no step decreases the spent total. -/
theorem step_monotonic (s : LedgerState) (r : Request) :
    s.spent ≤ (step s r).spent := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inl hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inr hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retransmit => simp [step, hopen, hkind]
    | replyPositive => simp [step, hopen, hkind]
    | replyNegative => simp [step, hopen, hkind]
    | rollback => simp [step, hopen, hkind]
    | succeed =>
      by_cases hpos : s.outcome = Outcome.positive
      · simp [step, hopen, hkind, hpos]
      · simp [step, hopen, hkind, hpos]
  · simp [step, hopen]

/-- 2.3-04 atomic emission: a charge or a fresh retry commits the balance, the
    spent total, the outbox entry and the identity watermark in one step. -/
theorem emission_atomic (s : LedgerState) (r : Request)
    (hopen : s.terminal = Terminal.open)
    (hkind : r.kind = Kind.charge ∨ r.kind = Kind.retry)
    (hfresh : s.highest < r.ident) (hafford : r.cost ≤ s.available) :
    (step s r).available = s.available - r.cost ∧
    (step s r).spent = s.spent + r.cost ∧
    (step s r).outbox = s.outbox ++ [r.ident] ∧
    (step s r).highest = r.ident := by
  have hshape := emission_step s r hopen hkind hfresh hafford
  constructor
  · rw [hshape]
  · constructor
    · rw [hshape]
    · constructor
      · rw [hshape]
      · rw [hshape]

/-- 2.3-04 correct retry charges: a fresh retry adds exactly its own cost. -/
theorem retry_charges (s : LedgerState) (r : Request)
    (hopen : s.terminal = Terminal.open) (hkind : r.kind = Kind.retry)
    (hfresh : s.highest < r.ident) (hafford : r.cost ≤ s.available) :
    (step s r).spent = s.spent + r.cost :=
  (emission_atomic s r hopen (Or.inr hkind) hfresh hafford).right.left

/-- A fresh emission identity is not already in the outbox. -/
theorem fresh_not_in_outbox (s : LedgerState) (r : Request)
    (hfresh : s.highest < r.ident) (h : ∀ e ∈ s.outbox, e ≤ s.highest) :
    r.ident ∉ s.outbox := by
  intro hmem
  have hle := h r.ident hmem
  omega

/-- The outbox watermark invariant is preserved by every step. -/
theorem outbox_below_highest (s : LedgerState) (r : Request)
    (h : ∀ e ∈ s.outbox, e ≤ s.highest) :
    ∀ e ∈ (step s r).outbox, e ≤ (step s r).highest := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inl hkind) hf ha]
        intro e he
        rcases List.mem_append.1 he with he | he
        · exact Nat.le_trans (h e he) (Nat.le_of_lt hf)
        · rcases List.mem_singleton.1 he with rfl
          exact Nat.le_refl _
      · simp only [step, hopen, hkind, hf, ha]
        exact h
      · simp only [step, hopen, hkind, hf, ha]
        exact h
      · simp only [step, hopen, hkind, hf, ha]
        exact h
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inr hkind) hf ha]
        intro e he
        rcases List.mem_append.1 he with he | he
        · exact Nat.le_trans (h e he) (Nat.le_of_lt hf)
        · rcases List.mem_singleton.1 he with rfl
          exact Nat.le_refl _
      · simp only [step, hopen, hkind, hf, ha]
        exact h
      · simp only [step, hopen, hkind, hf, ha]
        exact h
      · simp only [step, hopen, hkind, hf, ha]
        exact h
    | retransmit => simp only [step, hopen, hkind]; exact h
    | replyPositive => simp only [step, hopen, hkind]; exact h
    | replyNegative => simp only [step, hopen, hkind]; exact h
    | rollback => simp only [step, hopen, hkind]; exact h
    | succeed =>
      by_cases hpos : s.outcome = Outcome.positive
      · simp only [step, hopen, hkind, hpos]
        exact h
      · simp only [step, hopen, hkind, hpos]
        exact h
  · simp only [step, hopen]
    exact h

/-- The outbox only grows: emission history is never dropped. -/
theorem step_outbox_grows (s : LedgerState) (r : Request) :
    s.outbox.length ≤ (step s r).outbox.length := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inl hkind) hf ha]
        simp
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inr hkind) hf ha]
        simp
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
      · simp [step, hopen, hkind, hf, ha]
    | retransmit => simp [step, hopen, hkind]
    | replyPositive => simp [step, hopen, hkind]
    | replyNegative => simp [step, hopen, hkind]
    | rollback => simp [step, hopen, hkind]
    | succeed =>
      by_cases hpos : s.outcome = Outcome.positive
      · simp [step, hopen, hkind, hpos]
      · simp [step, hopen, hkind, hpos]
  · simp [step, hopen]

/-- 2.3-04 success only after a positive result: the success terminal is
    reached in one step only from an open state holding a positive reply, or
    the state was already in the absorbing success terminal. -/
theorem success_needs_positive (s : LedgerState) (r : Request)
    (h : (step s r).terminal = Terminal.success) :
    (s.terminal = Terminal.open ∧ s.outcome = Outcome.positive) ∨
    s.terminal = Terminal.success := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | succeed =>
      cases hob : s.outcome with
      | positive => exact Or.inl ⟨hopen, rfl⟩
      | pending => simp [step, hopen, hkind, hob] at h
      | negative => simp [step, hopen, hkind, hob] at h
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
      · simp [step, hopen, hkind, hf, ha] at h
    | retransmit => simp [step, hopen, hkind] at h
    | replyPositive => simp [step, hopen, hkind] at h
    | replyNegative => simp [step, hopen, hkind] at h
    | rollback => simp [step, hopen, hkind] at h
  · cases hterm : s.terminal with
    | success => exact Or.inr rfl
    | rejected =>
      simp [step, hopen] at h
      rw [hterm] at h
      exact absurd h (by decide : ¬(Terminal.rejected = Terminal.success))
    | «open» => exact absurd hterm hopen

/-- The arithmetic bounds are preserved by every step. -/
theorem step_preserves_bounds (s : LedgerState) (r : Request)
    (hcon : s.available + s.spent = Budget) (hsp : s.spent ≤ Budget) :
    (step s r).available + (step s r).spent = Budget ∧ (step s r).spent ≤ Budget := by
  by_cases hopen : s.terminal = Terminal.open
  · cases hkind : r.kind with
    | charge =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inl hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
    | retry =>
      by_cases hf : s.highest < r.ident <;> by_cases ha : r.cost ≤ s.available
      · rw [emission_step s r hopen (Or.inr hkind) hf ha]
        simp <;> omega
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
      · simp [step, hopen, hkind, hf, ha, hcon, hsp]
    | retransmit => simp [step, hopen, hkind, hcon, hsp]
    | replyPositive => simp [step, hopen, hkind, hcon, hsp]
    | replyNegative => simp [step, hopen, hkind, hcon, hsp]
    | rollback => simp [step, hopen, hkind, hcon, hsp]
    | succeed =>
      by_cases hpos : s.outcome = Outcome.positive
      · simp [step, hopen, hkind, hpos, hcon, hsp]
      · simp [step, hopen, hkind, hpos, hcon, hsp]
  · simp [step, hopen, hcon, hsp]

/-- 2.3-05 scenario bound: seven remain after the initial charge and the
    retransmission, with one outbox entry. -/
theorem retransmission_keeps_seven :
    afterRetransmit.available = 7 ∧ afterRetransmit.spent = 3 ∧ afterRetransmit.outbox = [1] := by
  decide

/-- 2.3-05 scenario bound: five remain after the retry, rollback keeps the
    charges, the history and the rejected terminal. -/
theorem rollback_keeps_five :
    afterRollback.available = 5 ∧ afterRollback.spent = 5 ∧
    afterRollback.terminal = Terminal.rejected ∧ afterRollback.outbox = [1, 2] := by
  decide

/-- 2.3-05 targeted scenario: a success without a positive reply is refused. -/
theorem success_refused_without_reply :
    refusedSuccess.terminal = Terminal.open := by
  decide

/-- 2.3-05 targeted scenario: a negative reply cannot enable the success. -/
theorem negative_reply_cannot_succeed :
    (step (step afterCharge2 ⟨1, 0, Kind.replyNegative⟩) ⟨2, 0, Kind.succeed⟩).terminal
      = Terminal.open := by
  decide

/-- The approved success scenario terminates in the success terminal. -/
theorem success_path :
    afterSuccess.terminal = Terminal.success ∧ afterSuccess.available = 7 := by
  decide

/-- The approved BIR charge primitive (budget consume): success encodes the
    balance above 2^32, failure returns the unchanged balance. -/
def chargePrimitive (available cost : Nat) : Nat :=
  if cost ≤ available then 4294967296 + (available - cost) else available

/-- 2.3-06 relation for the BIR artifact path on the approved scenario. -/
theorem bir_charge_relation :
    chargePrimitive 10 3 = 4294967303 ∧ chargePrimitive 7 2 = 4294967301 := by
  decide

/-- The approved WASM terminal dispatch (tests/fixtures/ledger/Terminal.wat):
    tags 1 charge(3), 2 retransmit, 3 retry(2), 4 rollback, 5 success, 6
    reject; outcome 1 is a positive reply. -/
def dispatchValue (tag outcome available _spent : Nat) : Option Nat :=
  match tag with
  | 1 => some (available - InitialCharge)
  | 2 => some available
  | 3 => some (available - RetryCost)
  | 4 => some available
  | 5 => if outcome = 1 then some available else none
  | 6 => some available
  | _ => none

/-- 2.3-06 relation for the WASM artifact path on the approved scenario. -/
theorem wasm_dispatch_relation :
    dispatchValue 1 0 10 0 = some 7 ∧ dispatchValue 2 0 7 3 = some 7 ∧
    dispatchValue 3 0 7 5 = some 5 ∧ dispatchValue 4 0 5 5 = some 5 ∧
    dispatchValue 5 1 5 5 = some 5 ∧ dispatchValue 6 0 5 5 = some 5 ∧
    dispatchValue 5 0 5 5 = none := by
  decide

def main (args : List String) : IO UInt32 := do
  let numbers := args.filterMap (fun arg => arg.toNat?)
  match args, numbers with
  | ["charge", _, _], [available, cost] =>
    IO.println (chargePrimitive available cost)
    return 0
  | ["retransmit", _], [available] =>
    IO.println available
    return 0
  | ["dispatch", _, _, _, _], [tag, outcome, available, spent] =>
    match dispatchValue tag outcome available spent with
    | some value =>
      IO.println value
      return 0
    | none =>
      IO.println "trap"
      return 4
  | _, _ =>
    IO.eprintln "usage: Ledger.lean charge AVAILABLE COST | retransmit AVAILABLE | dispatch TAG OUTCOME AVAILABLE SPENT"
    return 2
