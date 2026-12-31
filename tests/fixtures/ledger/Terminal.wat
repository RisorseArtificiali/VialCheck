(module
  ;; Terminal dispatch for the approved ledger revision:
  ;; tags 1 charge(3) 2 retransmit 3 retry(2) 4 rollback 5 success 6 reject.
  ;; The outcome parameter is 1 for a positive reply and 0 otherwise.
  (func (export "dispatch") (param $tag i32) (param $outcome i32)
        (param $available i64) (param $spent i64) (result i64)
    (if (result i64) (i32.eq (local.get $tag) (i32.const 1))
      (then (i64.sub (local.get $available) (i64.const 3)))
      (else
      (if (result i64) (i32.eq (local.get $tag) (i32.const 2))
        (then (local.get $available))
        (else
        (if (result i64) (i32.eq (local.get $tag) (i32.const 3))
          (then (i64.sub (local.get $available) (i64.const 2)))
          (else
          ;; rollback keeps the charged amount
          (if (result i64) (i32.eq (local.get $tag) (i32.const 4))
            (then (local.get $available))
            (else
            ;; success needs a positive outcome
            (if (result i64) (i32.eq (local.get $tag) (i32.const 5))
              (then
                (if (result i64) (i32.eq (local.get $outcome) (i32.const 1))
                  (then (local.get $available))
                  (else (unreachable))))
              (else
              (if (result i64) (i32.eq (local.get $tag) (i32.const 6))
                (then (local.get $available))
                (else (unreachable)))))))))))))))
