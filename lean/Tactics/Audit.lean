import Lean

open Lean Elab Command Meta

namespace VialCheck.Tactics

private def supportedAxioms : List Name :=
  [``propext, ``Classical.choice, ``Quot.sound]

private def audit (proof expected : Syntax) (refutation : Bool) : Term.TermElabM Unit := do
  let env ← getEnv
  let some proofInfo := env.find? proof.getId |
    throwErrorAt proof "proof declaration is missing"
  let some goalInfo := env.find? expected.getId |
    throwErrorAt expected "goal declaration is missing"
  unless ← isDefEq goalInfo.type (mkSort .zero) do
    throwErrorAt expected "the goal declaration must denote a proposition"
  let claim := mkConst expected.getId
  let target := if refutation then mkApp (mkConst ``Not) claim else claim
  unless ← isDefEq proofInfo.type target do
    throwErrorAt proof "proof type differs from the expected statement"

  let axioms ← Lean.collectAxioms proof.getId
  let disallowed := axioms.toList.filter (fun name => !supportedAxioms.contains name)
  unless disallowed.isEmpty do
    throwErrorAt proof ("unapproved proof axioms: " ++ String.intercalate ", " (disallowed.map Name.toString))

  let names := axioms.toList.map Name.toString
  let names := names.mergeSort (fun a b => decide (a ≤ b))
  let audit := Json.mkObj [
    ("proof", toJson proof.getId.toString),
    ("goal", toJson expected.getId.toString),
    ("kind", toJson (if refutation then "refutation" else "proof")),
    ("type", toJson (← ppExpr proofInfo.type).pretty),
    ("axioms", toJson names),
  ]
  logInfo ("VIALCHECK_PROOF_AUDIT " ++ audit.compress)

elab "#vialcheck_audit " proof:ident " against " expected:ident : command =>
  liftTermElabM (audit proof expected false)

elab "#vialcheck_refutation " proof:ident " against " expected:ident : command =>
  liftTermElabM (audit proof expected true)

end VialCheck.Tactics
