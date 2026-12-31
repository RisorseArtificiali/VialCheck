import Tactics.Job

open Lean

namespace VialCheck.Tactics

structure CheckResult where
  stage : String
  outcome : Outcome
deriving ToJson

private def checkedModule (lean : String) (directory : System.FilePath)
    (library : String) (stem : String) (limits : Limits) : IO Outcome := do
  let result ← runLean lean directory #[
    "--json", "-DwarningAsError=true", "-DmaxHeartbeats=" ++ toString limits.heartbeats,
    "--memory=" ++ toString limits.memory_mib, "-o", stem ++ ".olean", stem ++ ".lean"
  ] limits (some library)
  let outcome := classify result
  if outcome.status != "compiled" then return outcome
  let artifact := directory / (stem ++ ".olean")
  if !(← artifact.pathExists) || (← IO.FS.readBinFile artifact).isEmpty then
    return { outcome with status := "infrastructure_error", reason := "missing_olean" }
  return outcome

def check (lean : String) (directory : System.FilePath) (request : Request) : IO CheckResult := do
  let inherited ← IO.getEnv "LEAN_PATH"
  let library := directory.toString ++ ((inherited.filter (fun p => !p.isEmpty)).map (fun p => ":" ++ p)).getD ""
  let bootstrap : Limits := { wall_ms := 30000, memory_mib := 4096, heartbeats := 2000000 }
  for stem in ["Tactics/Strategies", "Tactics/Audit"] do
    let built ← checkedModule lean directory library stem bootstrap
    if built.status != "compiled" then
      return { stage := stem, outcome := built }

  let specification ← checkedModule lean directory library "GoalSpec" request.limits
  if specification.status != "compiled" then
    return { stage := "specification", outcome := specification }

  let symbol := if request.mode == "automatic" then "vialcheck_generated" else request.proof_symbol
  let candidate ←
    if request.mode == "automatic" then pure (generatedProof request.statement)
    else do
      let fragment ← IO.FS.readFile (directory / "ProofInput.lean")
      pure ("import GoalSpec\nimport Tactics.Strategies\n\n" ++ fragment)
  IO.FS.writeFile (directory / "ProofCandidate.lean") candidate
  let proof ← checkedModule lean directory library "ProofCandidate" request.limits
  if proof.status != "compiled" then
    return { stage := "proof", outcome := proof }

  let command := if request.mode == "counterexample" then "#vialcheck_refutation " else "#vialcheck_audit "
  let kind := if request.mode == "counterexample" then "refutation" else "proof"
  let auditSource := "import Tactics.Audit\nimport ProofCandidate\n\n" ++
    command ++ symbol ++ " against " ++ request.statement ++ "\n"
  IO.FS.writeFile (directory / "AuditRun.lean") auditSource
  let audit ← runLean lean directory #[
    "--json", "-DwarningAsError=true", "-DmaxHeartbeats=" ++ toString request.limits.heartbeats,
    "--memory=" ++ toString request.limits.memory_mib, "AuditRun.lean"
  ] request.limits (some library)
  return { stage := "audit", outcome := classify audit (some (symbol, request.statement, kind)) }

end VialCheck.Tactics
