import Resume

-- Targeted control 2.3-11: a delivery that keeps the matched effect pending
-- re-accepts the repeated reply and re-emits an effect each time. The
-- approved revision erases the matched effect on acceptance, so the repeated
-- reply matches nothing and emits nothing: after two deliveries the pending
-- relation still holds exactly the un-answered emission.
def duplicateDeliver (s : EffectState) (r : Reply) : EffectState :=
  if s.ledger.terminal = Terminal.open then
    match s.pending.filter (fun p => p.branch = s.branch ∧ p.seq = r.seq ∧ p.ident = r.ident) with
    | [] => s
    | matched :: _ =>
      { ledger := { s.ledger with outcome := if r.positive then Outcome.positive else Outcome.negative }
        branch := s.branch
        nextSeq := s.nextSeq + 1
        pending := s.pending ++ [{ branch := s.branch, seq := s.nextSeq, ident := matched.ident, cost := 0 }] }
  else s

def duplicateOnce : EffectState := duplicateDeliver s3 activeReply

def duplicateTwice : EffectState := duplicateDeliver duplicateOnce activeReply

example : duplicateTwice.pending.length = 1 := by decide
example : duplicateTwice.nextSeq = 3 := by decide
