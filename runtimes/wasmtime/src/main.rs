use std::io::{self, BufRead, Write};
use std::process::ExitCode;

use wasmtime::{Engine, Instance, Module, Store, TypedFunc};

fn parse_decimal_u32(value: &str) -> Option<u32> {
    if value.is_empty() || !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    value.parse::<u32>().ok()
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 7 {
        eprintln!("usage: wasmtime_trace.rs MODE WASM INIT_EXPORT STEP_EXPORT STATE_EXPORT INITIAL_U32");
        return ExitCode::from(2);
    }
    let mode = &args[1];
    let wasm_path = &args[2];
    let init_export = &args[3];
    let step_export = &args[4];
    let state_export = &args[5];
    let initial_u32_str = &args[6];

    let initial_u32: u32 = match parse_decimal_u32(initial_u32_str) {
        Some(v) => v,
        None => {
            eprintln!("error: INITIAL_U32 must be an exact unsigned decimal u32");
            return ExitCode::from(2);
        }
    };

    if mode != "explicit" && mode != "instance" {
        eprintln!("error: MODE must be 'explicit' or 'instance'");
        return ExitCode::from(2);
    }

    let engine = Engine::default();
    let module_bytes = match std::fs::read(wasm_path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("error: cannot read WASM file '{}': {}", wasm_path, e);
            return ExitCode::from(2);
        }
    };
    let module = match Module::new(&engine, &module_bytes) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("error: cannot compile WASM module: {}", e);
            return ExitCode::from(2);
        }
    };

    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = stdout.lock();

    let mut index: u64 = 0;
    let mut state: u32 = initial_u32;
    let mut store: Option<Store<()>> = None;
    let mut instance: Option<Instance> = None;

    fn init_instance(
        engine: &Engine,
        module: &Module,
        init_export: &str,
        step_export: &str,
        state_export: &str,
        state: u32,
    ) -> Result<(Store<()>, Instance), String> {
        let mut store = Store::new(engine, ());
        let instance = Instance::new(&mut store, module, &[])
            .map_err(|e| format!("failed to instantiate module: {}", e))?;
        let init_func = instance
            .get_typed_func::<i32, ()>(&mut store, init_export)
            .map_err(|e| format!("missing or wrong-signature INIT_EXPORT '{}': {}", init_export, e))?;
        let _step_func = instance.get_typed_func::<i32, i64>(&mut store, step_export).map_err(|error| format!("missing or wrong-signature STEP_EXPORT '{}': {}", step_export, error))?;
        let _state_func = get_state_func(&mut store, &instance, state_export)?;
        init_func
            .call(&mut store, state as i32)
            .map_err(|e| format!("trap in INIT_EXPORT '{}': {}", init_export, e))?;
        Ok((store, instance))
    }

    fn init_explicit_instance(
        engine: &Engine,
        module: &Module,
        step_export: &str,
    ) -> Result<(Store<()>, Instance), String> {
        let mut store = Store::new(engine, ());
        let instance = Instance::new(&mut store, module, &[])
            .map_err(|e| format!("failed to instantiate module: {}", e))?;
        let _step_func = get_step_func(&mut store, &instance, step_export)?;
        Ok((store, instance))
    }

    fn get_step_func(
        store: &mut Store<()>,
        instance: &Instance,
        step_export: &str,
    ) -> Result<TypedFunc<(i32, i32), i64>, String> {
        instance
            .get_typed_func::<(i32, i32), i64>(store, step_export)
            .map_err(|e| format!("missing or wrong-signature STEP_EXPORT '{}': {}", step_export, e))
    }

    fn get_state_func(
        store: &mut Store<()>,
        instance: &Instance,
        state_export: &str,
    ) -> Result<TypedFunc<(), i32>, String> {
        instance
            .get_typed_func::<(), i32>(store, state_export)
            .map_err(|e| format!("missing_state_field:value; state export '{}': {}", state_export, e))
    }

    if mode == "instance" {
        match init_instance(&engine, &module, init_export, step_export, state_export, initial_u32) {
            Ok((s, i)) => {
                store = Some(s);
                instance = Some(i);
            }
            Err(e) => {
                eprintln!("error: {}", e);
                return ExitCode::from(2);
            }
        }
    } else {
        match init_explicit_instance(&engine, &module, step_export) {
            Ok((s, i)) => {
                store = Some(s);
                instance = Some(i);
            }
            Err(e) => {
                eprintln!("error: {}", e);
                return ExitCode::from(2);
            }
        }
    }

    for line_result in stdin.lock().lines() {
        let line = match line_result {
            Ok(l) => l,
            Err(e) => {
                eprintln!("error: failed to read stdin: {}", e);
                return ExitCode::from(2);
            }
        };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let parts: Vec<&str> = trimmed.split_whitespace().collect();
        if parts.len() != 2 || (parts[0] != "step" && parts[0] != "restart") {
            eprintln!("error: malformed command '{}': expected 'step N' or 'restart N'", trimmed);
            return ExitCode::from(2);
        }
        let cmd = parts[0];
        let n: u32 = match parse_decimal_u32(parts[1]) {
            Some(v) => v,
            None => {
                eprintln!("error: malformed command '{}': N must be an exact unsigned decimal u32", trimmed);
                return ExitCode::from(2);
            }
        };

        let mut effect_word: u32 = 0;
        let mut resulting_state: u32;

        if cmd == "restart" {
            if mode == "instance" {
                match init_instance(&engine, &module, init_export, step_export, state_export, n) {
                    Ok((mut s, i)) => {
                        let observed = match get_state_func(&mut s, &i, state_export)
                            .and_then(|f| f.call(&mut s, ()).map_err(|e| e.to_string()))
                        {
                            Ok(v) => v as u32,
                            Err(e) => {
                                let _ = writeln!(out, "{}\t-\t{}", index, 0);
                                eprintln!("error: missing_state_field:value; {}", e);
                                return ExitCode::from(2);
                            }
                        };
                        resulting_state = observed;
                        store = Some(s);
                        instance = Some(i);
                    }
                    Err(e) => {
                        eprintln!("error: {}", e);
                        return ExitCode::from(2);
                    }
                }
            } else {
                match init_explicit_instance(&engine, &module, step_export) {
                    Ok((s, i)) => {
                        store = Some(s);
                        instance = Some(i);
                    }
                    Err(e) => {
                        eprintln!("error: {}", e);
                        return ExitCode::from(2);
                    }
                }
                state = n;
                resulting_state = n;
            }
            effect_word = 0;
        } else {
            if mode == "explicit" {
                let s = store.as_mut().unwrap();
                let i = instance.as_ref().unwrap();
                let step_func = match get_step_func(&mut *s, i, step_export) {
                    Ok(f) => f,
                    Err(e) => {
                        eprintln!("error: {}", e);
                        return ExitCode::from(2);
                    }
                };
                let result = match step_func.call(&mut *s, (state as i32, n as i32)) {
                    Ok(r) => r,
                    Err(e) => {
                        eprintln!("error: trap in STEP_EXPORT '{}': {}", step_export, e);
                        return ExitCode::from(2);
                    }
                };
                let low32 = (result as u32) & 0xFFFF_FFFF;
                let high32 = ((result as u64) >> 32) as u32;
                effect_word = high32;
                resulting_state = low32;
                state = low32;
            } else {
                let s = store.as_mut().unwrap();
                let i = instance.as_ref().unwrap();
                let step_func = match i.get_typed_func::<i32, i64>(&mut *s, step_export) {
                    Ok(f) => f,
                    Err(e) => {
                        eprintln!("error: missing or wrong-signature STEP_EXPORT '{}': {}", step_export, e);
                        return ExitCode::from(2);
                    }
                };
                let result = match step_func.call(&mut *s, n as i32) {
                    Ok(r) => r,
                    Err(e) => {
                        eprintln!("error: trap in STEP_EXPORT '{}': {}", step_export, e);
                        return ExitCode::from(2);
                    }
                };
                let low32 = (result as u32) & 0xFFFF_FFFF;
                let high32 = ((result as u64) >> 32) as u32;
                effect_word = high32;
                let state_func = match get_state_func(&mut *s, i, state_export) {
                    Ok(f) => f,
                    Err(e) => {
                        let _ = writeln!(out, "{}\t-\t{}", index, effect_word);
                        eprintln!("error: missing_state_field:value; {}", e);
                        return ExitCode::from(2);
                    }
                };
                let queried = match state_func.call(&mut *s, ()) {
                    Ok(v) => v,
                    Err(e) => {
                        let _ = writeln!(out, "{}\t-\t{}", index, effect_word);
                        eprintln!("error: missing_state_field:value; trap in STATE_EXPORT '{}': {}", state_export, e);
                        return ExitCode::from(2);
                    }
                };
                let queried_u32 = queried as u32;
                if queried_u32 != low32 {
                    eprintln!("error: state mismatch: queried state {} != low32 of step result {}", queried_u32, low32);
                    return ExitCode::from(2);
                }
                resulting_state = queried_u32;
                state = queried_u32;
            }
        }

        if writeln!(out, "{}\t{}\t{}", index, resulting_state, effect_word).is_err() { eprintln!("error: failed to write trace"); return ExitCode::from(9); }
        index += 1;
    }

    if out.flush().is_err() { eprintln!("error: failed to write trace"); return ExitCode::from(9); }
    ExitCode::SUCCESS
}
