import Lean

namespace VialCheck.Obligations

structure SourcePosition where
  path : String
  line : Nat
  column : Nat
deriving Lean.FromJson, Lean.ToJson

structure Operation where
  id : String
  kind : String
  source : SourcePosition
  bound : Option Nat
  callee : Option String
  contract : Option String
  premises : List String
  dependencies : List String
deriving Lean.FromJson, Lean.ToJson

structure FunctionDescriptor where
  id : String
  operations : List Operation
deriving Lean.FromJson, Lean.ToJson

structure StatementBinding where
  goal_id : String
  statement : String
deriving Lean.FromJson, Lean.ToJson

structure ProgramDescriptor where
  version : Nat
  property_id : String
  profile : String
  target : String
  target_digest : String
  specification_sha256 : String
  assumptions_sha256 : String
  entrypoints : List String
  functions : List FunctionDescriptor
  statement_bindings : Option (List StatementBinding)
deriving Lean.FromJson, Lean.ToJson

structure UnprovedGoal where
  id : String
  kind : String
  status : String
  property_id : String
  function_id : String
  operation_id : String
  source : SourcePosition
  target : String
  target_digest : String
  bound : Option Nat
  contract : Option String
  premises : List String
  dependencies : List String
  statement : Option String
deriving Lean.ToJson

structure CoverageGap where
  id : String
  property_id : String
  function_id : String
  operation_id : String
  source : SourcePosition
  target : String
  target_digest : String
  bound : Option Nat
  contract : Option String
  reason : String
  affected_goals : List String
  premises : List String
  dependencies : List String
deriving Lean.ToJson

structure Report where
  version : Nat
  property_id : String
  profile : String
  target : String
  target_digest : String
  specification_sha256 : String
  assumptions_sha256 : String
  goals : List UnprovedGoal
  gaps : List CoverageGap
deriving Lean.ToJson

private def supportedGoals (operation : Operation) : List String :=
  match operation.kind with
  | "initialize" => ["initialization"]
  | "arithmetic" => ["arithmetic"]
  | "step" => ["step"]
  | "loop" => ["loop_initialization", "loop_preservation", "loop_progress"]
  | "memory" => ["memory_bounds"]
  | "call" => ["call"]
  | "effect" => ["effect_request", "effect_reply"]
  | "progress" => ["progress"]
  | _ => ["operation"]

private def gapReason (functions : List String) (operation : Operation) : Option String :=
  match operation.kind with
  | "initialize" | "arithmetic" | "step" => none
  | "loop" | "memory" | "progress" =>
      if operation.bound.isSome || operation.contract.isSome then none
      else some "missing bound or contract"
  | "call" =>
      if functions.contains (operation.callee.getD "") || operation.contract.isSome then none
      else some "unresolved call without contract"
  | "effect" =>
      if operation.contract.isSome then none else some "effect without contract"
  | _ => some "unsupported operation"

private def identifier (s : String) : Bool :=
  !s.isEmpty && s.toList.all (fun c => c.isAlphanum || c == '_' || c == '-' || c == '.')

private def sha256 (s : String) : Bool :=
  s.length == 64 && s.toList.all (fun c => c.isDigit || "abcdef".contains c)

private def positionValid (source : SourcePosition) : Bool :=
  !source.path.isEmpty && decide (source.line > 0) && decide (source.column > 0)

private def unique (ids : List String) : Bool :=
  ids.eraseDups.length == ids.length

private def validate (p : ProgramDescriptor) : Except String Unit := do
  unless p.version == 1 do throw "unsupported obligation input version"
  unless identifier p.property_id && identifier p.profile && identifier p.target do
    throw "invalid property, profile or target identifier"
  unless sha256 p.target_digest && sha256 p.specification_sha256 && sha256 p.assumptions_sha256 do
    throw "invalid target or specification digest"
  let functions := p.functions.map (fun f => f.id)
  unless !p.entrypoints.isEmpty && unique p.entrypoints && p.entrypoints.all functions.contains do
    throw "entrypoints must be unique known functions"
  unless unique functions && functions.all identifier do
    throw "function identifiers must be valid and unique"
  for f in p.functions do
    let ids := f.operations.map (fun op => op.id)
    unless unique ids && ids.all identifier do
      throw ("invalid or duplicate operation IDs in " ++ f.id)
    unless f.operations.all (fun op => positionValid op.source) do
      throw ("missing source position in " ++ f.id)
    for op in f.operations do
      if op.contract == some "" || op.callee == some "" then
        throw ("empty contract or call target at " ++ f.id ++ "/" ++ op.id)

private def callees (f : FunctionDescriptor) : List String :=
  f.operations.filterMap (fun op => if op.kind == "call" then op.callee else none)

private def visit (functions : List FunctionDescriptor) (fuel : Nat)
    (pending seen : List String) : List String :=
  match fuel, pending with
  | 0, _ => seen
  | _, [] => seen
  | fuel + 1, id :: rest =>
    if seen.contains id then visit functions fuel rest seen
    else
      let extra := (functions.find? (fun f => f.id == id)).map callees |>.getD []
      visit functions fuel (rest ++ extra) (id :: seen)

private def stableId (p : ProgramDescriptor) (f : FunctionDescriptor) (op : Operation) (kind : String) : String :=
  String.intercalate "/" [p.property_id, p.target, f.id, op.id, kind]

private def dependencies (op : Operation) : List String :=
  (op.dependencies ++ (op.callee.map (fun id => ["function:" ++ id])).getD []).eraseDups

def generate (p : ProgramDescriptor) : Except String Report := do
  validate p
  let count := p.functions.foldl (fun n f => n + (callees f).length) p.entrypoints.length
  let selected := visit p.functions (count + 1) p.entrypoints []
  let functions := p.functions.map (fun f => f.id)
  let bindings := p.statement_bindings.getD []
  unless unique (bindings.map (fun b => b.goal_id)) && bindings.all (fun b => !b.statement.isEmpty) do
    throw "invalid or duplicate statement binding"
  let mut goals : List UnprovedGoal := []
  let mut gaps : List CoverageGap := []
  for f in p.functions do
    if selected.contains f.id then
      for op in f.operations do
        let kinds := supportedGoals op
        match gapReason functions op with
        | some reason =>
          gaps := {
            id := stableId p f op "gap", property_id := p.property_id, function_id := f.id,
            operation_id := op.id, source := op.source, target := p.target, target_digest := p.target_digest,
            reason := reason, bound := op.bound, contract := op.contract,
            affected_goals := kinds.map (stableId p f op),
            premises := op.premises, dependencies := dependencies op
          } :: gaps
        | none =>
          for kind in kinds do
            let goalId := stableId p f op kind
            goals := {
              id := goalId, kind := kind, status := "open", property_id := p.property_id,
              statement := (bindings.find? (fun b => b.goal_id == goalId)).map (fun b => b.statement),
              function_id := f.id, operation_id := op.id, source := op.source, target := p.target,
              target_digest := p.target_digest, bound := op.bound, contract := op.contract,
              premises := op.premises, dependencies := dependencies op
            } :: goals
  unless bindings.all (fun b => goals.any (fun goal => goal.id == b.goal_id)) do
    throw "statement binding names an unknown or uncovered goal"
  return {
    version := 1, property_id := p.property_id, profile := p.profile, target := p.target,
    target_digest := p.target_digest, specification_sha256 := p.specification_sha256,
    assumptions_sha256 := p.assumptions_sha256,
    goals := goals.mergeSort (fun a b => decide (a.id ≤ b.id)),
    gaps := gaps.mergeSort (fun a b => decide (a.id ≤ b.id))
  }

end VialCheck.Obligations

def main (args : List String) : IO UInt32 := do
  match args with
  | [path] =>
    try
      let input ← IO.FS.readFile path
      let parsed : Except String VialCheck.Obligations.Report := do
        let json ← Lean.Json.parse input
        let program : VialCheck.Obligations.ProgramDescriptor ← Lean.fromJson? json
        VialCheck.Obligations.generate program
      match parsed with
      | .ok report =>
        IO.println (Lean.toJson report).compress
        return 0
      | .error error =>
        IO.eprintln error
        return 2
    catch error =>
      IO.eprintln error.toString
      return 2
  | _ =>
    IO.eprintln "usage: lean --run lean/Obligations/Generate.lean PROGRAM.json"
    return 2
