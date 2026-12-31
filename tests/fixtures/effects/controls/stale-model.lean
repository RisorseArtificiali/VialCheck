import Resume

-- Targeted control 2.3-11: a delivery that accepts a reply from an abandoned
-- branch must fail the stale-response property. The approved revision refuses
-- the late reply of branch 1 while branch 2 is active; this mutation ignores
-- the branch check.
def staleDeliver (s : EffectState) (r : Reply) : EffectState :=
  if s.ledger.terminal = Terminal.open then
    match s.pending.filter (fun p => p.seq = r.seq ∧ p.ident = r.ident) with
    | [] => s
    | matched :: _ =>
      let outcome := if r.positive then Outcome.positive else Outcome.negative
      { ledger := { s.ledger with outcome := outcome }
        branch := s.branch
        nextSeq := s.nextSeq
        pending := s.pending.eraseP (fun p => p = matched) }
  else s

example : staleDeliver s3 lateReply = s3 := by decide
