/-
E9 study: component composition over the toy bounded buffer. The provider
offers two contracts; the client's premise needs the exact stored value
back. With the strong provider contract the premise is discharged by the
provider's kernel-checked theorem; with the weaker guarantee the same
client goal stays an open obligation. The scope binding alone is evidence
`assumed`; only a kernel-checked theorem is `proved`; runtime capture
evidence stays separate from both.
-/
namespace VialCheckStudy.E9

def Capacity : Nat := 4

structure Buffer where
  stored : Option Nat
  size : Nat

/-- Put a value into the bounded buffer. Past capacity the put is a no-op. -/
def put (b : Buffer) (v : Nat) : Buffer :=
  if b.size < Capacity then { stored := some v, size := b.size + 1 } else b

/-- Take the stored value out; an empty buffer returns none. -/
def take (b : Buffer) : Option (Buffer × Nat) :=
  match b.stored with
  | some v => some ({ b with stored := none }, v)
  | none => none

/-- Provider, strong contract: within capacity, put then take returns the
exact stored value and leaves one occupied slot behind. -/
theorem provider_strong (b : Buffer) (v : Nat) (h : b.size < Capacity) :
    take (put b v) = some ({ stored := none, size := b.size + 1 }, v) := by
  simp [put, take, h]

/-- Provider, weaker contract: within capacity, put then take returns some
value in the released slot — not necessarily the stored one. -/
theorem provider_weak (b : Buffer) (v : Nat) (h : b.size < Capacity) :
    ∃ w, take (put b v) = some ({ stored := none, size := b.size + 1 }, w) := by
  exact ⟨v, provider_strong b v h⟩

/-- The client premise: after a put within capacity the take yields the
exact stored value. With the strong provider contract the premise is
discharged by the provider's theorem — the client goal is proved. -/
theorem client_discharged (b : Buffer) (v : Nat) (h : b.size < Capacity)
    (provider : ∀ (b' : Buffer) (v' : Nat), b'.size < Capacity →
      take (put b' v') = some ({ stored := none, size := b'.size + 1 }, v')) :
    (take (put b v)).map Prod.snd = some v := by
  rw [provider b v h]
  rfl

/-- The same client premise against the weaker provider guarantee: the
returned value is some `w`, not provably the stored `v`. The discharge
attempt fails and the client goal stays an open obligation. -/
theorem client_open (b : Buffer) (v : Nat) (h : b.size < Capacity)
    (provider : ∀ (b' : Buffer) (v' : Nat), b'.size < Capacity →
      ∃ w, take (put b' v') = some ({ stored := none, size := b'.size + 1 }, w)) :
    (take (put b v)).map Prod.snd = some v := by
  sorry

/-- Runtime spot check on concrete values, kept separate from the formal
discharge above. -/
example : (take (put { stored := none, size := 0 } 3)).map Prod.snd = some 3 := by
  decide

end VialCheckStudy.E9
