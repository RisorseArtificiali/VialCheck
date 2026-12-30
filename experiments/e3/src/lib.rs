// VialCheck E3 fixture: budget check (accepted 10,3 / rejected 10,11).
#[no_mangle]
pub extern "C" fn vialcheck_budget_ok(limit: u32, spent: u32) -> u32 {
    if spent <= limit { 1 } else { 0 }
}

#[no_mangle]
pub extern "C" fn vialcheck_version() -> u32 {
    3
}
