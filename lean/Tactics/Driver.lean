import Tactics.Check

open Lean VialCheck.Tactics

private def send (fields : List (String × Json)) (code : UInt32) : IO UInt32 := do
  IO.println (Json.mkObj (("version", toJson (1 : Nat)) :: fields)).compress
  return code

private def failure (status diagnostic : String) : IO UInt32 :=
  send [("ok", toJson false), ("status", toJson status), ("diagnostic", toJson diagnostic)] 2

private def execute (lean : String) (directory : System.FilePath)
    (request : Request) (report : GoalReport) : IO UInt32 := do
  if let .error reason := validateRequest request report then
    return ← failure "invalid" reason
  if request.action == "list" then
    return ← send [
      ("ok", toJson true), ("status", toJson "listed"), ("property_id", toJson report.property_id),
      ("goals", toJson report.goals), ("gaps", toJson report.gaps)
    ] 0
  match selectedGoal report request.goal_id with
  | .error reason => failure "invalid" reason
  | .ok goal =>
    let fields := [("property_id", toJson report.property_id), ("goal", goal)]
    if request.action == "explain" then
      return ← send ([("ok", toJson true), ("status", toJson "explained")] ++ fields) 0
    if request.action == "export" then
      return ← send ([
        ("ok", toJson true), ("status", toJson "exported"),
        ("statement", toJson request.statement), ("lean_source", toJson (generatedProof request.statement))
      ] ++ fields) 0

    let checked ← check lean directory request
    let ok := checked.outcome.status == "proved"
    return ← send ([
      ("ok", toJson ok), ("status", toJson checked.outcome.status),
      ("statement", toJson request.statement), ("specification_sha256", toJson request.specification_sha256),
      ("mode", toJson request.mode), ("assistance", toJson request.assistance),
      ("limits", toJson request.limits), ("stage", toJson checked.stage), ("outcome", toJson checked.outcome)
    ] ++ fields) (if ok then 0 else if checked.outcome.status == "infrastructure_error" then 2 else 1)

def main (args : List String) : IO UInt32 := do
  match args with
  | [lean] =>
    try
      let directory ← IO.Process.getCurrentDir
      let request : Except String Request ← parseFile (directory / "Request.json")
      let report : Except String GoalReport ← parseFile (directory / "Obligations.json")
      match request, report with
      | .ok request, .ok report => execute lean directory request report
      | .error reason, _ | _, .error reason => failure "invalid" reason
    catch error =>
      failure "infrastructure_error" error.toString
  | _ => failure "invalid" "the driver requires the configured Lean executable"
