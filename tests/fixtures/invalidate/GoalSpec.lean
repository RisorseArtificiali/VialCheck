/-
Approved specification for the invalidation fixture (issue 36).
-/
def rootRegular : Prop := ∀ n : Nat, n ≤ n + 2
def leafRegular : Prop := ∀ n : Nat, n ≤ n + 4
def regular : Prop := ∀ n : Nat, n ≤ n + 2
