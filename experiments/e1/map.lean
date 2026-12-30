-- Sketch: available 10, charge 3 -> remaining 7; rollback restores 10; swapped fields rejected.
-- Fixture-only; NOT a BIR/WASM observation. Do not equate with linked protocol.
structure Ledger where
  available : Nat
  cost : Nat
  deriving Repr

def charge (l : Ledger) : Ledger :=
  if l.cost <= l.available then { available := l.available - l.cost, cost := l.cost }
  else l

def rollback (_l : Ledger) (orig : Ledger) : Ledger := orig

def swapped_rejected (l : Ledger) : Bool :=
  !(l.available < l.cost && l.cost > 0)

-- Fixture checks (not measured)
#eval (charge { available := 10, cost := 3 }).available
#eval (rollback (charge { available := 10, cost := 3 }) { available := 10, cost := 3 }).available
#eval swapped_rejected { available := 3, cost := 10 }
