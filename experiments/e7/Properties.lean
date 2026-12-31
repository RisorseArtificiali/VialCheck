/-
E7 study: handwritten reference statements for the toy ledger rules,
written independently of the generated draft in experiments/e7/translate.blood.
The ledger lives in the model domain (Nat); the concrete UInt32 domain is
bound by the approved u32-to-nat mapping and its range obligations in
lean/Mapping/Explicit.lean. Every `sorry` marks an unproven statement
awaiting review. Lean approval governs certification.
-/
namespace VialCheckStudy.E7

structure Ledger where
  available : Nat
  consumed : Nat

inductive Op where
  | charge
  | rollback
  | retransmit

axiom step : Op → Ledger → Ledger

theorem conservation (op : Op) (pre : Ledger) (post : Ledger)
    (h : step op pre = post) :
    pre.available + pre.consumed = post.available + post.consumed := by
  sorry

theorem monotonic_spending (op : Op) (pre : Ledger) (post : Ledger)
    (h : step op pre = post) :
    post.consumed ≥ pre.consumed := by
  sorry

theorem retransmission (pre : Ledger) (post : Ledger)
    (h : step Op.retransmit pre = post) :
    step Op.retransmit post = post := by
  sorry

end VialCheckStudy.E7
