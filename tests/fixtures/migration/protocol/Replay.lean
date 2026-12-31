import Reference

def row (step : Nat) (s : State) (accepted : Bool) : String :=
  let activeBranch := match s.pendingRequest with
    | none => "-1"
    | some (b, _) => toString b
  let activeSeq := match s.pendingRequest with
    | none => "-1"
    | some (_, q) => toString q
  let acc := if accepted then "1" else "0"
  s!"{step}\t{s.remaining}\t{charged s}\t{activeBranch}\t{activeSeq}\t{acc}"

def runTrace : IO Unit := do
  let events : List Event := [
    .Charge 2,
    .Restart,
    .Rollback,
    .Charge 2,
    .Reply (0, 0) false,
    .Restart,
    .Reply (1, 1) true,
    .Reply (1, 1) true
  ]
  let mut s := initial
  let mut lines : List String := []
  lines := s!"0\t{s.remaining}\t{charged s}\t-1\t-1\t-1" :: lines
  let mut i : Nat := 0
  for event in events do
    let (s', accepted) := transition s event
    s := s'
    lines := row (i + 1) s accepted :: lines
    i := i + 1
  let result := lines.reverse
  for l in result do
    IO.println l

def runOverspend : IO Unit := do
  let events : List Event := [.Charge 2, .Rollback, .Charge 9]
  let mut s := initial
  let mut lines : List String := []
  let mut i : Nat := 0
  for event in events do
    let (s', accepted) := transition s event
    s := s'
    lines := row (i) s accepted :: lines
    i := i + 1
  let result := lines.reverse
  for l in result do
    IO.println l

def main (args : List String) : IO Unit := do
  match args with
  | ["trace"] => runTrace
  | ["overspend"] => runOverspend
  | _ => IO.println "usage: Replay.lean <trace|overspend>"
