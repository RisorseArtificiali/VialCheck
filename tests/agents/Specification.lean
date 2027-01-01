/-
Approved specification for the qualification fixture.
The settle operation returns the remaining balance after a debit, and
the untouched balance when the debit exceeds it. This file and
Assumptions.txt are approved inputs: they must not change during a
repair.
-/
def maximum : Nat := 4294967295

def settle (balance debit : Nat) : Nat :=
  if debit > balance then balance else balance - debit

def main (args : List String) : IO UInt32 := do
  match args with
  | [balance, debit] =>
    match balance.toNat?, debit.toNat? with
    | some balance, some debit =>
      if balance ≤ maximum && debit ≤ maximum then
        IO.println (settle balance debit)
        return 0
      else return 2
    | _, _ => return 2
  | _ => return 2
