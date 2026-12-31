import Ledger

-- Targeted control 2.3-05: a success transition that skips the positive
-- outcome guard must fail the open-terminal property. The approved model
-- refuses to succeed while no positive reply has been received.
def unguardedStep (s : LedgerState) (r : Request) : LedgerState :=
  if s.terminal = Terminal.open then
    match r.kind with
    | Kind.succeed => { s with terminal := Terminal.success }
    | _ => step s r
  else s

example : (unguardedStep afterCharge ⟨2, 0, Kind.succeed⟩).terminal = Terminal.open := by decide
