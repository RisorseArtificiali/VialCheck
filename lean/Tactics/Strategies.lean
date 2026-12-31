import Lean
import Std.Tactic.BVDecide

open Lean Elab Tactic

elab "vialcheck_auto" : tactic => do
  evalTactic (← `(tactic|
    first
    | (rfl <;> done)
    | (simp <;> done)
    | (simp_all <;> done)
    | (omega <;> done)
    | (bv_decide <;> done)
    | ((split <;> first | simp | omega) <;> done)
    | skip))
