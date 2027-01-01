import Policy

/-
Dogfood study (#55): the certification-side audit. The safety properties of
Policy.lean are kernel-checked against the Lean MODEL of the #47 decision
table; this module records what links those proofs to the ACTUAL engine and
names every residual circular trust assumption. The binding itself is
mechanical, not formal: tests/dogfood/verify.sh compiles the engine
(src/policy/evaluate.blood) into the policy-runner binary, enumerates the
full observation grid through BOTH implementations and requires agreement on
every verdict, certification and cause vector — so the theorems hold of the
engine exactly as far as that enumeration agrees and the bytes match the
digests recorded in the audit. Nothing here certifies VialCheck itself.
-/

/-- The audit record: which engine bytes the model was bound to. The
    harness fills the digests from the actual tree — the engine source, the
    standalone runner, the normal compiled `vialcheck policy decide` CLI,
    the model source and the Lean checker driver (source and compiled
    executable); the comparison is verdict AND certification over the full
    grid. The theorems are about the model, the enumeration is a compiled
    observation, and the audit names the bridge as evidence, not proof. -/
structure EngineBinding where
  evaluateSource : String      -- src/policy/evaluate.blood, SHA-256 by the harness
  runnerBinary : String        -- the compiled policy-runner, SHA-256 by the harness
  cliBinary : String           -- the normal compiled CLI, SHA-256 by the harness
  modelSource : String         -- this file's sibling Policy.lean, SHA-256
  checkerSource : String       -- the Lean driver source, SHA-256
  checkerExecutable : String   -- the compiled driver, SHA-256
  gridAgreement : Nat          -- verdict+certification pairs compared over the full grid

/-- The residual circular trust assumptions, stated explicitly. Every item
    here is a step a future qualification would have to discharge or accept
    as trusted bootstrap. -/
inductive ResidualTrust where
 /-- The Lean kernel and toolchain that check the model proofs. -/
  | kernel
 /-- The Blood compiler and standard library that compile the engine. -/
  | bloodCompiler
 /-- The enumeration harness: grid agreement is evidence, not a proof, that
      the model matches the engine on all inputs. -/
  | enumerationNotProof
 /-- The observation DERIVERS (runtime measurement, replays, approval
      checks, cache validity) — the table decides correctly only if the
      observations fed to it are honest. -/
  | observationDerivers
  /-- The snapshot fed to the #48 baseline comparator: the comparator is a
      pure function of two documents, but the run snapshot itself is
      supplied evidence. -/
  | snapshotHonesty
  deriving DecidableEq

/-- The residual trust list, as the audit reports it. -/
def residualTrust : List ResidualTrust :=
  [.kernel, .bloodCompiler, .enumerationNotProof, .observationDerivers, .snapshotHonesty]

/-- 2.7-03 (model side): the audit links are honest — the residual list is
    nonempty and names the enumeration limit explicitly (a complete
    formal-equivalence proof between the Blood engine and this model is NOT
    claimed; grid agreement is). -/
theorem residual_trust_names_the_limit :
    residualTrust.length ≥ 1 ∧
    residualTrust.contains ResidualTrust.enumerationNotProof = true ∧
    residualTrust.contains ResidualTrust.snapshotHonesty = true := by
  decide

/-- 2.7-01 (model side): the invalid-cache concern reduces to observations —
    a stale or corrupted cache entry can only matter if it produces a
    dishonest observation (a proved state without a valid proof). The table
    itself never promotes: any bir or wasm state other than `proved` — which
    is exactly what an invalid entry must be re-derived as — fails or blocks
    certification. This is the model-level statement; the engine-level
    control (a corrupted cache entry is re-checked, not reused) runs in the
    harness against the real cache. -/
theorem invalid_cache_cannot_promote (o : Observations) :
    (o.bir ≠ .proved ∨ o.wasm ≠ .proved) →
    decideCertification o .release (decideVerdict o .release) ≠ .complete := by
  -- Release completes only on a pass; a pass requires BOTH proof states to
  -- be exactly `proved`. With either state not `proved` the release guard
  -- evaluates false on a fully concrete observation, so the verdict fails
  -- and the certification is incomplete or blocked — never complete. The
  -- observation structure is finite: full case analysis is exhaustive.
  intro h
  rcases o with ⟨rt, bir, wasm, spec, con, cov⟩
  rcases h with hbir | hwasm <;>
    cases bir <;> cases wasm <;> cases rt <;> cases spec <;> cases con <;> cases cov <;>
    first
      | exact hbir rfl
      | exact hwasm rfl
      | simp_all [decideVerdict, decideCertification, blocksCertification]

#check @residual_trust_names_the_limit
#check @invalid_cache_cannot_promote
