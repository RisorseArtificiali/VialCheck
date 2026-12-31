namespace VialCheck.Mapping

structure ConcreteLedger where
  available : UInt32
  consumed : UInt32

structure ModelLedger where
  available : Nat
  consumed : Nat

def explicitProjection (concrete : ConcreteLedger) : ModelLedger where
  available := concrete.available.toNat
  consumed := concrete.consumed.toNat

theorem available_lt (concrete : ConcreteLedger) :
    (explicitProjection concrete).available < 2 ^ 32 := by
  exact UInt32.toNat_lt concrete.available

theorem consumed_lt (concrete : ConcreteLedger) :
    (explicitProjection concrete).consumed < 2 ^ 32 := by
  exact UInt32.toNat_lt concrete.consumed

example : (explicitProjection { available := 0, consumed := 10 }).available = 0 := by
  rfl

example : (explicitProjection { available := 0, consumed := 10 }).consumed = 10 := by
  rfl

example : (explicitProjection { available := 10, consumed := 4294967295 }).available = 10 := by
  rfl

example : (explicitProjection { available := 10, consumed := 4294967295 }).consumed = 4294967295 := by
  rfl

end VialCheck.Mapping
