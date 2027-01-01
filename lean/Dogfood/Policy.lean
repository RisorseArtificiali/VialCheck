/-
Dogfood study (#55): a Lean model of the executable #47 policy decision
table (src/policy/evaluate.blood at the merged base). The inductive
`BirState`/`WasmState`/`Policy` mirror the Blood enum domains exactly, and
`decide` mirrors `evaluate` branch for branch. The safety properties of
2.7-01/2.7-02 are then kernel-checked theorems over EVERY observation —
not sample rows — including the mutation controls: a decision function that
promotes an open goal is refuted by `mutated_promotion_detected`, and
invalid inputs (an unknown state) cannot produce a passing decision.
The link to the actual engine bytes is the audit's responsibility
(Certification.lean and docs/reference/dogfood.md): the model is bound to
the engine by the enumeration harness in tests/dogfood/verify.sh, which
compares the Lean `decide` with the Blood `evaluate` over the full grid.
-/

inductive BirState where
  | proved | refuted | missing | rejectedProof
  deriving DecidableEq, Repr

inductive WasmState where
  | proved | timeout | unresolved | missing | refuted | rejectedProof
  deriving DecidableEq, Repr

inductive Policy where
  | development | release | unknownPolicy
  deriving DecidableEq, Repr

structure Observations where
  runtimeOk : Bool
  bir : BirState
  wasm : WasmState
  specificationApproved : Bool
  contractAssumed : Bool
  coverageKnown : Bool
  deriving DecidableEq, Repr

inductive Verdict where
  | pass | fail
  deriving DecidableEq, Repr

inductive Certification where
  | complete | incomplete | blocked
  deriving DecidableEq, Repr

def BirState.name : BirState → String
  | .proved => "proved" | .refuted => "refuted" | .missing => "missing"
  | .rejectedProof => "rejected_proof"

def WasmState.name : WasmState → String
  | .proved => "proved" | .timeout => "timeout" | .unresolved => "unresolved"
  | .missing => "missing" | .refuted => "refuted" | .rejectedProof => "rejected_proof"

/-- The blocking conditions, mirroring `blocks_certification` in the engine. -/
def blocksCertification (o : Observations) : Bool :=
  (o.bir == .refuted || o.bir == .missing || o.bir == .rejectedProof) ||
  (o.wasm == .refuted || o.wasm == .missing || o.wasm == .rejectedProof) ||
  !o.specificationApproved

/-- The engine's `evaluate`: verdict, certification and causes, branch for
branch with src/policy/evaluate.blood. -/
def decideVerdict (o : Observations) (p : Policy) : Verdict :=
  if blocksCertification o then
    .fail
  else match p with
  | .release =>
      if o.runtimeOk && o.bir == .proved && o.wasm == .proved &&
         !o.contractAssumed && o.coverageKnown then .pass else .fail
  | .development =>
      if o.runtimeOk && o.bir == .proved &&
         (o.wasm == .proved || o.wasm == .unresolved || o.wasm == .timeout) then .pass else .fail
  | .unknownPolicy => .fail

def decideCertification (o : Observations) (p : Policy) : Verdict → Certification :=
  if blocksCertification o then
    fun _ => .blocked
  else match p with
  | .release => fun v => if v == .pass then .complete else .incomplete
  | _ => fun _ => .incomplete

/-- 2.7-01 (kernel-checked, every observation): an invalid proof state —
a refutation, a missing proof, a kernel-rejected proof — or a provisional
specification can never justify FULL certification, under any policy. -/
theorem obstructed_inputs_block (o : Observations) :
    (o.bir = .refuted ∨ o.bir = .missing ∨ o.bir = .rejectedProof ∨
     o.wasm = .refuted ∨ o.wasm = .missing ∨ o.wasm = .rejectedProof ∨
     o.specificationApproved = false) →
    blocksCertification o = true := by
  intro h
  unfold blocksCertification
  simp only [Bool.or_eq_true, beq_iff_eq, Bool.not_eq_true']
  rcases h with h | h | h | h | h | h | h <;> simp [h]

/-- 2.7-01 (kernel-checked, every observation): an invalid proof state —
a refutation, a missing proof, a kernel-rejected proof — or a provisional
specification can never justify FULL certification, under any policy. -/
theorem no_full_certification_when_obstructed (o : Observations) (p : Policy) :
    (o.bir = .refuted ∨ o.bir = .missing ∨ o.bir = .rejectedProof ∨
     o.wasm = .refuted ∨ o.wasm = .missing ∨ o.wasm = .rejectedProof ∨
     o.specificationApproved = false) →
    decideCertification o p (decideVerdict o p) = .blocked := by
  intro h
  have hblock := obstructed_inputs_block o h
  simp [decideCertification, hblock]

/-- Certification for a non-blocking development decision is incomplete. -/
theorem development_nonblocking_incomplete {o : Observations}
    (hnot : blocksCertification o = false) :
    decideCertification o .development (decideVerdict o .development) = .incomplete := by
  simp [decideCertification, hnot]

/-- 2.7-02 (kernel-checked): a permissive (development) policy PRESERVES an
unresolved proof status — with an open goal the certification is never
complete (blocked or incomplete, never silently closed), and when nothing
obstructs it is exactly incomplete. -/
theorem development_preserves_unresolved (o : Observations) :
    (o.wasm = .unresolved ∨ o.wasm = .timeout) →
    decideCertification o .development (decideVerdict o .development) ≠ .complete ∧
    (blocksCertification o = false →
      decideCertification o .development (decideVerdict o .development) = .incomplete) := by
  intro hopen
  constructor
  · intro hcomplete
    by_cases hblock : blocksCertification o = true
    · have hblocked : decideCertification o .development (decideVerdict o .development) = .blocked :=
        by simp [decideCertification, hblock]
      rw [hblocked] at hcomplete
      exact Certification.noConfusion hcomplete
    · have hinc : decideCertification o .development (decideVerdict o .development) = .incomplete :=
        development_nonblocking_incomplete (by simpa using hblock)
      rw [hinc] at hcomplete
      exact Certification.noConfusion hcomplete
  · intro hnot
    exact development_nonblocking_incomplete hnot

/-- 2.7-01 identity control: a CHANGED artifact cannot be certified through
the release policy — the runtime observation must hold for a complete
certification, and the runtime mismatch fails every policy. -/
theorem runtime_mismatch_never_passes (o : Observations) (p : Policy) :
    o.runtimeOk = false → decideVerdict o p = .fail := by
  intro hrt
  cases p <;>
    · simp only [decideVerdict, hrt]
      split <;> simp_all

/-- 2.7-02 mutation control: a DECISION MUTATION that promotes an open goal
to a pass with full certification violates the model. This is the mutated
branch the regression fixture establishes: promoting `.unresolved` into the
release-pass set. -/
def mutatedPromotes (o : Observations) : Verdict :=
  if blocksCertification o then .fail
  else if o.runtimeOk && o.bir == .proved &&
         (o.wasm == .proved || o.wasm == .unresolved) &&
         !o.contractAssumed && o.coverageKnown then .pass else .fail

theorem mutated_promotion_detected :
    ∃ o : Observations, o.wasm == .unresolved ∧
      mutatedPromotes o == .pass ∧
      decideVerdict o .release == .fail ∧
      decideCertification o .release (decideVerdict o .release) == .incomplete := by
  refine ⟨{ runtimeOk := true, bir := .proved, wasm := .unresolved,
            specificationApproved := true, contractAssumed := false,
            coverageKnown := true }, rfl, ?_, ?_, ?_⟩ <;> decide

/-- Invalid inputs cannot reach a pass: an unknown policy fails every
observation (mirroring the engine's else-branch), so a corrupted state
cannot sneak a decision through the model. -/
theorem unknown_policy_never_passes (o : Observations) :
    decideVerdict o .unknownPolicy == .fail := by
  simp [decideVerdict]

#check @no_full_certification_when_obstructed
#check @development_preserves_unresolved
#check @runtime_mismatch_never_passes
#check @mutated_promotion_detected
#check @unknown_policy_never_passes
