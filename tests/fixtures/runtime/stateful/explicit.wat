(module
  (func $hk_step_explicit (param $state i32) (param $input i32) (result i64)
    (local $new i32)
    (local.set $new (i32.add (local.get $state) (local.get $input)))
    (i64.or
      (i64.extend_i32_u (local.get $new))
      (i64.shl (i64.extend_i32_u (local.get $input)) (i64.const 32))))
  (export "hk_step_explicit" (func $hk_step_explicit))
  (export "apply" (func $hk_step_explicit)))
