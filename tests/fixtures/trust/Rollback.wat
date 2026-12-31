(module
  (func (export "dispatch") (param $tag i32) (param $available i32) (result i32)
    (if (result i32) (i32.eq (local.get $tag) (i32.const 7))
      (then (local.get $available))
      (else
        (if (result i32) (i32.eq (local.get $tag) (i32.const 4))
          (then (i32.add (local.get $available) (i32.const 1)))
          (else (i32.const -1)))))))
