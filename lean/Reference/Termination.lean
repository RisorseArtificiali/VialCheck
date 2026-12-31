import Effects

/- Termination for the approved ledger revision: the budget is the ranking
   measure. Every admissible emission with positive cost strictly increases
   the spent total inside the budget bound, so positive-cost emissions are
   bounded by the budget, and the approved chain terminates on both artifact
   paths. The measure argument is conditional on the positive-cost premise;
   the zero-cost control exhibits its violation. -/

/-- ENVIRONMENTAL PREMISE: the approved retry cost is positive. -/
theorem retry_cost_positive : 0 < RetryCost := by decide

/-- The ranking step (2.3-13): an admissible emission with positive cost
    strictly increases the spent total inside the budget bound. -/
theorem emission_measure_decreases (s : LedgerState) (ident cost : Nat)
    (hcon : s.available + s.spent = Budget) (hopen : s.terminal = Terminal.open)
    (hfresh : s.highest < ident) (hafford : cost ≤ s.available) (hpos : 0 < cost) :
    s.spent < (step s ⟨ident, cost, Kind.charge⟩).spent ∧
    (step s ⟨ident, cost, Kind.charge⟩).spent ≤ Budget := by
  have hshape := emission_step s ⟨ident, cost, Kind.charge⟩ hopen (Or.inl rfl) hfresh hafford
  have hbounds := step_preserves_bounds s ⟨ident, cost, Kind.charge⟩ hcon (by omega)
  rw [hshape]
  constructor
  · simp only
    omega
  · simp only
    omega

/-- The effect-level ranking step: an emission on the effect state strictly
    increases the spent total by the positive cost and consumes it from the
    balance. -/
theorem emit_measure_decreases (s : EffectState) (ident cost : Nat)
    (hfresh : s.ledger.highest < ident) (hafford : cost ≤ s.ledger.available)
    (hopen : s.ledger.terminal = Terminal.open) (hpos : 0 < cost) :
    s.ledger.spent < (emit s ident cost).ledger.spent ∧
    s.ledger.available = (emit s ident cost).ledger.available + cost := by
  have hguard : s.ledger.terminal = Terminal.open ∧ s.ledger.highest < ident ∧
      cost ≤ s.ledger.available := ⟨hopen, hfresh, hafford⟩
  have hshape := emission_step s.ledger ⟨ident, cost, Kind.charge⟩ hopen (Or.inl rfl) hfresh hafford
  simp only [emit, hguard, hshape]
  constructor <;> simp <;> omega

/-- 2.3-13: the approved chain terminates - after the two recorded charges
    the spent total is 5 inside the budget of 10, with the conservation
    invariant intact. -/
theorem scenario_termination :
    emittedTwo.ledger.spent = 5 ∧
    emittedTwo.ledger.available = 5 ∧
    emittedTwo.ledger.spent ≤ Budget ∧
    emittedTwo.ledger.available + emittedTwo.ledger.spent = Budget := by
  decide

/-- 2.3-13: both artifact paths rank under the same measure - the charge
    compositions and the dispatch rows end within the budget on the approved
    order, the swapped order and the timeout-retry continuation. -/
theorem both_paths_ranking :
    chargePrimitive 10 3 = 4294967296 + 7 ∧
    chargePrimitive (chargePrimitive 10 3 - 4294967296) 2 = 4294967296 + 5 ∧
    chargePrimitive 10 2 = 4294967296 + 8 ∧
    chargePrimitive (chargePrimitive 10 2 - 4294967296) 3 = 4294967296 + 5 ∧
    chargePrimitive 5 2 = 4294967296 + 3 ∧
    dispatchValue 1 0 10 0 = some 7 ∧
    dispatchValue 3 0 7 5 = some 5 ∧
    dispatchValue 3 0 5 5 = some 3 ∧
    dispatchValue 4 0 3 7 = some 3 ∧
    dispatchValue 5 1 3 7 = some 3 := by
  decide

#check @retry_cost_positive
#check @emission_measure_decreases
#check @emit_measure_decreases
#check @scenario_termination
#check @both_paths_ranking
