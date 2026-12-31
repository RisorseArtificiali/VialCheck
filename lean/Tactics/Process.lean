import Lean

namespace VialCheck.Tactics

structure Limits where
  wall_ms : Nat
  memory_mib : Nat
  heartbeats : Nat
deriving Lean.FromJson, Lean.ToJson

structure ProcessResult where
  exit_code : Nat
  termination : String
  stdout : String
  stderr : String
deriving Lean.ToJson

private def collect (handle : IO.FS.Handle) (limit : Nat) : IO (String × Bool) := do
  let mut buffer := ByteArray.empty
  let mut truncated := false
  repeat
    let chunk ← handle.read 4096
    if chunk.isEmpty then break
    let room := limit - buffer.size
    if chunk.size > room then
      truncated := true
      buffer := buffer.append (chunk.extract 0 room)
    else
      buffer := buffer.append chunk
  match String.fromUTF8? buffer with
  | some text => return (text, truncated)
  | none => return ("", true)

private def residentKiB (pid : UInt32) : IO (Option Nat) := do
  let sample ← IO.Process.output { cmd := "/bin/ps", args := #["-o", "rss=", "-p", toString pid] }
  if sample.exitCode == 0 then return sample.stdout.trimAscii.toString.toNat?
  return none

def runLean (lean : String) (directory : System.FilePath) (arguments : Array String)
    (limits : Limits) (library : Option String := none) : IO ProcessResult := do
  let env := match library with
    | some leanPath => #[("LEAN_PATH", some leanPath)]
    | none => #[]
  let begin ← IO.monoMsNow
  let child ← IO.Process.spawn {
    cmd := lean, args := arguments, cwd := some directory, env := env,
    stdin := .null, stdout := .piped, stderr := .piped, setsid := true
  }
  let stdoutTask ← IO.asTask (collect child.stdout 131072) .dedicated
  let stderrTask ← IO.asTask (collect child.stderr 131072) .dedicated
  let mut termination := "completed"
  let mut code ← child.tryWait
  try
    while code.isNone do
      let now ← IO.monoMsNow
      if now - begin ≥ limits.wall_ms then
        termination := "timeout"
        try child.kill catch _ => pure ()
        code := some (← child.wait)
      else
        let observed ← residentKiB child.pid
        if observed.any (fun kib => decide (kib > limits.memory_mib * 1024)) then
          termination := "memory_exhaustion"
          try child.kill catch _ => pure ()
          code := some (← child.wait)
        else
          IO.sleep 20
          code ← child.tryWait
  catch error =>
    try child.kill catch _ => pure ()
    try discard child.wait catch _ => pure ()
    throw error

  let out ← IO.ofExcept stdoutTask.get
  let err ← IO.ofExcept stderrTask.get
  if termination == "completed" && (out.2 || err.2) then
    termination := "output_limit"
  return { exit_code := (code.getD 2).toNat, termination := termination, stdout := out.1, stderr := err.1 }

end VialCheck.Tactics
