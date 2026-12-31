import Tactics.Diagnostics

open Lean

namespace VialCheck.Tactics

structure Request where
  action : String
  goal_id : String
  statement : String
  proof_symbol : String
  mode : String
  assistance : String
  specification_sha256 : String
  limits : Limits
deriving FromJson, ToJson

structure GoalReport where
  version : Nat
  property_id : String
  specification_sha256 : String
  goals : List Json
  gaps : List Json
deriving FromJson

def parseFile [FromJson α] (path : System.FilePath) : IO (Except String α) := do
  let text ← IO.FS.readFile path
  return (Json.parse text).bind Lean.fromJson?

def selectedGoal (report : GoalReport) (id : String) : Except String Json := do
  let matchingGoals := report.goals.filter (fun goal => (goal.getObjValAs? String "id").toOption == some id)
  match matchingGoals with
  | [goal] => return goal
  | [] => throw "goal was not found"
  | _ => throw "goal ID is ambiguous"

private def symbolPart (part : String) : Bool :=
  match part.toList with
  | [] => false
  | first :: rest =>
    (first.isAlpha || first == '_') &&
      rest.all (fun c => c.isAlphanum || c == '_' || c == '\'')

def validSymbol (symbol : String) : Bool :=
  (symbol.splitOn ".").all symbolPart

def validateRequest (request : Request) (report : GoalReport) : Except String Unit := do
  unless report.version == 1 do throw "unsupported obligation report version"
  unless ["list", "explain", "export", "check"].contains request.action do
    throw "action must be list, explain, export or check"
  if request.action != "list" then
    discard (selectedGoal report request.goal_id)
  if request.action == "export" || request.action == "check" then
    unless validSymbol request.statement do throw "invalid Lean statement identifier"
    let goal ← selectedGoal report request.goal_id
    let bound ← (goal.getObjValAs? String "statement").mapError (fun _ => "goal has no bound Lean statement")
    unless bound == request.statement do throw "Lean statement differs from the selected goal binding"
  if request.action == "check" then
    unless ["automatic", "manual", "counterexample"].contains request.mode do
      throw "mode must be automatic, manual or counterexample"
    unless ["none", "human", "agent"].contains request.assistance &&
        (request.mode != "automatic" || request.assistance == "none") do
      throw "invalid assistance provenance"
    unless request.mode == "automatic" || validSymbol request.proof_symbol do
      throw "invalid Lean proof identifier"
    unless !request.specification_sha256.isEmpty &&
        request.specification_sha256 == report.specification_sha256 do
      throw "specification digest differs from the obligation report"
    unless request.limits.wall_ms > 0 && request.limits.memory_mib > 0 && request.limits.heartbeats > 0 do
      throw "proof resource limits must be positive"

def generatedProof (statement : String) : String :=
  "import GoalSpec\nimport Tactics.Strategies\n\n" ++
  "theorem vialcheck_generated : " ++ statement ++ " := by\n" ++
  "  unfold " ++ statement ++ "\n  repeat intro\n  vialcheck_auto\n"

end VialCheck.Tactics
