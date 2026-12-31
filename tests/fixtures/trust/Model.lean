def debit (available cost : Nat) : Nat :=
  if cost ≤ available then 4294967296 + (available - cost) else available

def dispatch (tag available : Nat) : Nat :=
  if tag = 7 then available else if tag = 4 then available + 1 else 0

def debitOrder : Prop :=
  ∀ available cost : Nat, (cost ≤ available) = (available ≥ cost)

def rollbackKeeps : Prop :=
  ∀ available : Nat, dispatch 7 available = available

def main (args : List String) : IO UInt32 := do
  match args with
  | [action, lhs, rhs] =>
    match lhs.toNat?, rhs.toNat? with
    | some lhs, some rhs =>
      if action = "debit" then
        IO.println (debit lhs rhs)
        return 0
      else if action = "dispatch" then
        IO.println (dispatch lhs rhs)
        return 0
      else return 2
    | _, _ => return 2
  | _ => return 2
