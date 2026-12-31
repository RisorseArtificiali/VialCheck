def maximum : Nat := 4294967295

def update (previous increment : Nat) : Nat × Nat :=
  if previous + increment ≤ maximum then (previous + increment, 1)
  else (previous, 0)

def successfulUpdate : Prop :=
  ∀ previous increment : Nat, previous + increment ≤ maximum →
    update previous increment = (previous + increment, 1)

def rejectedUpdate : Prop :=
  ∀ previous increment : Nat, maximum < previous + increment →
    update previous increment = (previous, 0)

def main (args : List String) : IO UInt32 := do
  match args with
  | [previous, increment] =>
    match previous.toNat?, increment.toNat? with
    | some previous, some increment =>
      if previous ≤ maximum && increment ≤ maximum then
        let (total, writes) := update previous increment
        IO.println (writes * (maximum + 1) + total)
        return 0
      else return 2
    | _, _ => return 2
  | _ => return 2
