import Ledger

/- Prefix reconstruction over recorded results for the approved ledger
   revision. A history records completed results in order and keeps the
   identities of abandoned requests for audit. Reconstruction replays
   recorded results only: it emits no external action and reverses no
   recorded charge. docs/reference/replay.md records the checkpoint, branch
   and history assumptions used on each path. -/

structure RecordedStep where
  request : Request
  after : LedgerState

structure ProtocolHistory where
  committed : List RecordedStep
  abandoned : List Nat

/-- Apply a recorded prefix to a starting state, following the approved
    revision for every recorded request. -/
def applyRecorded : LedgerState → List RecordedStep → LedgerState
  | s, [] => s
  | s, rec :: rest => applyRecorded (step s rec.request) rest

/-- The state the revision prescribes after a recorded prefix. -/
def stateAfter (h : List RecordedStep) : LedgerState := applyRecorded initialState h

/-- A prefix matches when every recorded result is exactly the step the
    revision prescribes from the state reached so far. -/
def matchesFrom : LedgerState → List RecordedStep → Prop
  | _, [] => True
  | s, rec :: rest => step s rec.request = rec.after ∧ matchesFrom rec.after rest

/-- Reconstruction replays recorded results without external effects: every
    replayed result must equal the recorded one. -/
def reconstructStep : Option LedgerState → RecordedStep → Option LedgerState
  | none, _ => none
  | some s, rec => if step s rec.request = rec.after then some rec.after else none

def reconstruct (h : List RecordedStep) : Option LedgerState :=
  h.foldl reconstructStep (some initialState)

/-- Reconstruction of a matching prefix reproduces the recorded prefix state
    exactly (induction on the recorded results). -/
theorem foldl_reconstruct_matches : ∀ (start : LedgerState) (h : List RecordedStep),
    matchesFrom start h → h.foldl reconstructStep (some start) = some (applyRecorded start h) := by
  intro start h
  induction h generalizing start with
  | nil => intro _; simp [applyRecorded]
  | cons rec rest ih =>
    intro hmatch
    obtain ⟨hstep, hrest⟩ := hmatch
    have hsplit : reconstructStep (some start) rec = some rec.after := by
      simp [reconstructStep, hstep]
    simp only [List.foldl, hsplit, applyRecorded, hstep]
    exact ih rec.after hrest

theorem reconstruct_of_matches (h : List RecordedStep)
    (hmatch : matchesFrom initialState h) :
    reconstruct h = some (stateAfter h) := by
  exact foldl_reconstruct_matches initialState h hmatch

/-- Every prefix of a matching history matches (allowed prefixes only). -/
theorem matchesFrom_take : ∀ (s : LedgerState) (h : List RecordedStep) (n : Nat),
    matchesFrom s h → matchesFrom s (h.take n) := by
  intro s h
  induction h generalizing s with
  | nil => intro n _; simp [matchesFrom]
  | cons rec rest ih =>
    intro n hmatch
    cases n with
    | zero => simp [matchesFrom]
    | succ n' =>
      obtain ⟨hstep, hrest⟩ := hmatch
      show step s rec.request = rec.after ∧ matchesFrom rec.after (rest.take n')
      exact ⟨hstep, ih rec.after n' hrest⟩

/-- Reconstruction reproduces every allowed prefix of a recorded history. -/
theorem reconstruct_prefix_matches (h : List RecordedStep) (n : Nat)
    (hmatch : matchesFrom initialState h) :
    reconstruct (h.take n) = some (applyRecorded initialState (h.take n)) :=
  foldl_reconstruct_matches initialState (h.take n) (matchesFrom_take initialState h n hmatch)

/-- Recorded prefixes preserve conservation and the spent bound, by induction
    on the recorded results. -/
theorem applyRecorded_preserves_bounds : ∀ (s : LedgerState) (h : List RecordedStep),
    s.available + s.spent = Budget → s.spent ≤ Budget →
    (applyRecorded s h).available + (applyRecorded s h).spent = Budget ∧
    (applyRecorded s h).spent ≤ Budget := by
  intro s h
  induction h generalizing s with
  | nil => intro hcon hsp; exact ⟨hcon, hsp⟩
  | cons rec rest ih =>
    intro hcon hsp
    have hnext := step_preserves_bounds s rec.request hcon hsp
    exact ih (step s rec.request) hnext.1 hnext.2

/-- Recorded prefixes never shrink the outbox: emission history survives
    reconstruction, by induction on the recorded results. -/
theorem applyRecorded_outbox_grows : ∀ (s : LedgerState) (h : List RecordedStep),
    s.outbox.length ≤ (applyRecorded s h).outbox.length := by
  intro s h
  induction h generalizing s with
  | nil => simp [applyRecorded]
  | cons rec rest ih =>
    exact Nat.le_trans (step_outbox_grows s rec.request) (ih (step s rec.request))

/-- The approved replay scenario: the initial charge is recorded, the later
    retry attempt (identity 2) is abandoned without a recorded result. -/
def chargeRecording : RecordedStep := ⟨⟨1, InitialCharge, Kind.charge⟩, afterCharge⟩

def checkpointHistory : ProtocolHistory := ⟨[chargeRecording], [2]⟩

/-- The checkpoint: the recorded state after the committed prefix. -/
def checkpoint : LedgerState := stateAfter [chargeRecording]

theorem scenario_matches : matchesFrom initialState [chargeRecording] := by
  constructor
  · decide
  · trivial

theorem scenario_reconstruct_checkpoint :
    reconstruct [chargeRecording] = some checkpoint := by
  decide

theorem scenario_checkpoint_values :
    checkpoint.available = 7 ∧ checkpoint.spent = 3 ∧ checkpoint.outbox = [1] := by
  decide

/-- Replay of the recorded checkpoint prefix emits nothing new: every replayed
    outbox identity is already in the checkpoint, so the comparison with the
    empty list holds. -/
theorem scenario_replay_new_emissions :
    ((reconstruct [chargeRecording]).getD initialState).outbox.filter
        (fun i => ¬ (i ∈ checkpoint.outbox)) = [] := by
  decide

/-- Replay of the recorded checkpoint prefix reverses no charge. -/
theorem scenario_replay_keeps_charge :
    ((reconstruct [chargeRecording]).getD initialState).spent = checkpoint.spent := by
  decide

#check @applyRecorded_preserves_bounds
#check @applyRecorded_outbox_grows
#check @foldl_reconstruct_matches
#check @reconstruct_of_matches
#check @matchesFrom_take
#check @reconstruct_prefix_matches
#check @scenario_matches
#check @scenario_reconstruct_checkpoint
#check @scenario_checkpoint_values
#check @scenario_replay_new_emissions
#check @scenario_replay_keeps_charge
#check @checkpoint
#check @stateAfter
#check @reconstruct
#check @matchesFrom
