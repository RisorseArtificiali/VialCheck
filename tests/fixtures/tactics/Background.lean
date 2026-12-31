#eval discard <| IO.Process.spawn {
  cmd := "/bin/sleep", args := #["5"],
  stdin := .null, stdout := .inherit, stderr := .inherit
}

theorem candidate : regular := by
  intro n
  omega
