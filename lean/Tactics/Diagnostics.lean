import Tactics.Process

open Lean

namespace VialCheck.Tactics

structure Residual where
  data : String
  file : String
  line : Nat
  column : Nat
deriving ToJson

structure Audit where
  proof : String
  goal : String
  kind : String
  statement : String
  axioms : List String
deriving ToJson

structure Outcome where
  status : String
  reason : String
  exit_code : Nat
  residuals : List Residual
  detail : String
  audit : Option Audit
deriving ToJson

private def field (value : Json) (name : String) : Option String :=
  (value.getObjValAs? String name).toOption

private def residual (value : Json) : Option Residual := do
  let data ← field value "data"
  let file ← field value "fileName"
  let pos ← (value.getObjVal? "pos").toOption
  let line ← (pos.getObjValAs? Nat "line").toOption
  let column ← (pos.getObjValAs? Nat "column").toOption
  return { data := data, file := file, line := line, column := column }

private def proofAudit (row : Json) : Option Audit := do
  if field row "severity" != some "information" then none else
    let data ← field row "data"
    let auditPrefix := "VIALCHECK_PROOF_AUDIT "
    if !data.startsWith auditPrefix then none else
      let record ← (Json.parse (data.drop auditPrefix.length).toString).toOption
      let proof ← field record "proof"
      let goal ← field record "goal"
      let kind ← field record "kind"
      let statement ← field record "type"
      let axioms ← (record.getObjValAs? (List String) "axioms").toOption
      return { proof := proof, goal := goal, kind := kind, statement := statement, axioms := axioms }

def classify (result : ProcessResult) (expected : Option (String × String × String) := none) : Outcome := Id.run do
  let lines := (result.stdout.splitOn "\n").filter (fun line => !line.trimAscii.isEmpty)
  let parsed := lines.filterMap (fun line => (Json.parse line).toOption)
  let errors := parsed.filter (fun row => field row "severity" == some "error")
  let openRows := errors.filter (fun row => field row "kind" == some "Tactic.unsolvedGoals")
  let residuals := openRows.filterMap residual
  let diagnostic := result.stdout ++ result.stderr
  let outcome := fun status reason audit =>
    { status := status, reason := reason, exit_code := result.exit_code,
      residuals := residuals, detail := diagnostic, audit := audit }
  if result.termination == "timeout" then
    return outcome "resource_limit" "timeout" none
  if result.termination == "memory_exhaustion" then
    return outcome "resource_limit" "memory_exhaustion" none
  if result.termination == "output_limit" then
    return outcome "infrastructure_error" "output_limit" none
  if errors.any (fun row => field row "kind" == some "runtime.maxHeartbeats") then
    return outcome "resource_limit" "max_heartbeats" none
  if result.exit_code != 0 then
    if !residuals.isEmpty && errors.length == openRows.length then
      return outcome "open" "unsolved_goals" none
    return outcome "rejected_proof" "lean_rejected" none
  if parsed.length != lines.length || !errors.isEmpty then
    return outcome "infrastructure_error" "invalid_lean_diagnostics" none
  match expected with
  | none => return outcome "compiled" "lean_compiled" none
  | some (proof, goal, kind) =>
    match parsed.filterMap proofAudit with
    | [audit] =>
      if audit.proof == proof && audit.goal == goal && audit.kind == kind then
        if kind == "refutation" then
          return outcome "refuted" "counterexample_checked" (some audit)
        if kind == "proof" then
          return outcome "proved" "kernel_checked" (some audit)
    | _ => pure ()
    return outcome "rejected_proof" "missing_or_wrong_audit" none

end VialCheck.Tactics
