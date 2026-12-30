use serde_json::{json, Value};
use std::env;
use std::fs;

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 || args.len() > 4 {
        eprintln!("usage: vialcheck-equivalence LEFT_REPORT RIGHT_REPORT [RULES]");
        std::process::exit(2);
    }
    let left_path = &args[1];
    let right_path = &args[2];
    let rules_path = args.get(3);

    let left_raw = read_json(left_path);
    let right_raw = read_json(right_path);
    let rules_raw = match rules_path {
        Some(p) => Some(read_json(p)),
        None => None,
    };

    let report = compare(&left_raw, &right_raw, rules_raw.as_ref());
    println!("{}", serde_json::to_string_pretty(&report).unwrap());
    if report["status"] == "mismatch" || report["status"] == "invalid" {
        std::process::exit(1);
    }
}

fn read_json(path: &str) -> Value {
    let text = fs::read_to_string(path).unwrap_or_else(|e| {
        eprintln!("error: cannot read {}: {}", path, e);
        std::process::exit(2);
    });
    serde_json::from_str(&text).unwrap_or_else(|e| {
        eprintln!("error: invalid JSON in {}: {}", path, e);
        std::process::exit(2);
    })
}

fn get_str<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(|x| x.as_str())
}

fn get_u64(v: &Value, key: &str) -> Option<u64> {
    v.get(key).and_then(|x| x.as_u64())
}

fn json_pointer_escape(s: &str) -> String {
    s.replace('~', "~0").replace('/', "~1")
}

fn parse_array_index(part: &str) -> Option<usize> {
    if part.is_empty() || !part.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    if part != "0" && part.starts_with('0') {
        return None;
    }
    part.parse::<usize>().ok()
}

fn get_at_path<'a>(v: &'a Value, path: &[String]) -> Option<&'a Value> {
    let mut cur = v;
    for part in path {
        match cur {
            Value::Object(map) => {
                cur = map.get(part)?;
            }
            Value::Array(arr) => {
                let idx = parse_array_index(part)?;
                cur = arr.get(idx)?;
            }
            _ => return None,
        }
    }
    Some(cur)
}

fn set_at_path(v: &mut Value, path: &[String], new_val: Value) -> bool {
    if path.is_empty() {
        *v = new_val;
        return true;
    }
    let mut cur = v;
    for (i, part) in path.iter().enumerate() {
        let last = i == path.len() - 1;
        match cur {
            Value::Object(map) => {
                if last {
                    map.insert(part.clone(), new_val.clone());
                    return true;
                }
                let next = map.entry(part.clone()).or_insert(Value::Object(serde_json::Map::new()));
                cur = next;
            }
            Value::Array(arr) => {
                let idx = match parse_array_index(part) {
                    Some(n) => n,
                    None => return false,
                };
                if idx >= arr.len() {
                    return false;
                }
                if last {
                    arr[idx] = new_val.clone();
                    return true;
                }
                cur = &mut arr[idx];
            }
            _ => return false,
        }
    }
    false
}

fn parse_path(s: &str) -> Result<Vec<String>, String> {
    if s.is_empty() {
        return Ok(Vec::new());
    }
    if !s.starts_with('/') {
        return Err(format!("path must start with '/': {}", s));
    }
    let mut parts = Vec::new();
    for raw in s.split('/').skip(1) {
        let mut out = String::new();
        let mut chars = raw.chars();
        while let Some(c) = chars.next() {
            if c == '~' {
                match chars.next() {
                    Some('0') => out.push('~'),
                    Some('1') => out.push('/'),
                    _ => return Err(format!("invalid JSON pointer escape in '{}'", s)),
                }
            } else {
                out.push(c);
            }
        }
        parts.push(out);
    }
    Ok(parts)
}

fn path_to_string(path: &[String]) -> String {
    if path.is_empty() {
        return "/".to_string();
    }
    let mut s = String::new();
    for part in path {
        s.push('/');
        s.push_str(&json_pointer_escape(part));
    }
    s
}

fn first_mismatch(a: &Value, b: &Value, path: &[String], excluded: &std::collections::HashSet<Vec<String>>) -> Option<(String, String)> {
    if excluded.contains(path) {
        return None;
    }
    match (a, b) {
        (Value::Object(am), Value::Object(bm)) => {
            let mut keys: Vec<&String> = am.keys().collect();
            for k in bm.keys() {
                if !am.contains_key(k) {
                    keys.push(k);
                }
            }
            keys.sort();
            for k in keys {
                let mut p = path.to_vec();
                p.push(k.clone());
                match (am.get(k), bm.get(k)) {
                    (Some(av), Some(bv)) => {
                        if let Some((step, p2)) = first_mismatch(av, bv, &p, excluded) {
                            return Some((step, p2));
                        }
                    }
                    (Some(_), None) => {
                        if excluded.contains(&p) {
                            continue;
                        }
                        return Some(("missing".to_string(), path_to_string(&p)));
                    }
                    (None, Some(_)) => {
                        if excluded.contains(&p) {
                            continue;
                        }
                        return Some(("missing".to_string(), path_to_string(&p)));
                    }
                    (None, None) => {}
                }
            }
            None
        }
        (Value::Array(aa), Value::Array(ba)) => {
            let len = aa.len().max(ba.len());
            for i in 0..len {
                let mut p = path.to_vec();
                p.push(i.to_string());
                match (aa.get(i), ba.get(i)) {
                    (Some(av), Some(bv)) => {
                        if let Some((step, p2)) = first_mismatch(av, bv, &p, excluded) {
                            return Some((step, p2));
                        }
                    }
                    (Some(_), None) => {
                        if excluded.contains(&p) {
                            continue;
                        }
                        return Some(("missing".to_string(), path_to_string(&p)));
                    }
                    (None, Some(_)) => {
                        if excluded.contains(&p) {
                            continue;
                        }
                        return Some(("missing".to_string(), path_to_string(&p)));
                    }
                    (None, None) => {}
                }
            }
            None
        }
        _ => {
            if a != b {
                Some(("value".to_string(), path_to_string(path)))
            } else {
                None
            }
        }
    }
}

fn typed_leaf_value(v: &Value) -> Option<Value> {
    match v {
        Value::String(s) => Some(json!({"type": "string", "value": s})),
        Value::Number(n) => {
            if n.is_i64() || n.is_u64() {
                Some(json!({"type": "integer", "value": n.to_string()}))
            } else {
                None
            }
        }
        _ => None,
    }
}

fn is_supported_correlate_leaf(v: &Value) -> bool {
    match v {
        Value::String(_) => true,
        Value::Number(n) => n.is_i64() || n.is_u64(),
        _ => false,
    }
}

fn normalize_leaf(v: &Value) -> Option<Value> {
    typed_leaf_value(v)
}

fn remove_at_path(v: &mut Value, path: &[String]) -> bool {
    if path.is_empty() {
        return false;
    }
    let mut cur = v;
    for (i, part) in path.iter().enumerate() {
        let last = i == path.len() - 1;
        match cur {
            Value::Object(map) => {
                if last {
                    return map.remove(part).is_some();
                }
                match map.get_mut(part) {
                    Some(next) => cur = next,
                    None => return false,
                }
            }
            Value::Array(arr) => {
                let idx = match parse_array_index(part) {
                    Some(n) => n,
                    None => return false,
                };
                if idx >= arr.len() {
                    return false;
                }
                if last {
                    arr[idx] = Value::Null;
                    return true;
                }
                cur = &mut arr[idx];
            }
            _ => return false,
        }
    }
    false
}

fn apply_exclude_rule(obs: &mut Value, scope: &str, path: &[String]) -> bool {
    let mut full_path = vec![scope.to_string()];
    full_path.extend(path.iter().cloned());
    remove_at_path(obs, &full_path)
}

fn apply_correlate_rule(
    left_obs: &mut Value,
    right_obs: &mut Value,
    path: &[String],
    forward: &mut std::collections::HashMap<String, String>,
    reverse: &mut std::collections::HashMap<String, String>,
    errors: &mut Vec<String>,
    step_index: u64,
) -> (bool, String) {
    // Validate both leaves before mutating any maps or observations.
    let left_val = get_at_path(left_obs, path).cloned();
    let right_val = get_at_path(right_obs, path).cloned();

    let left_present = left_val.is_some();
    let right_present = right_val.is_some();
    let left_supported = left_val.as_ref().map(|v| is_supported_correlate_leaf(v)).unwrap_or(false);
    let right_supported = right_val.as_ref().map(|v| is_supported_correlate_leaf(v)).unwrap_or(false);

    if !left_present && !right_present {
        return (true, "skipped_missing_path".to_string());
    }

    if left_present && !left_supported {
        errors.push(format!("step {}: correlate-id unsupported left leaf at {}", step_index, path_to_string(path)));
        return (false, "invalid".to_string());
    }
    if right_present && !right_supported {
        errors.push(format!("step {}: correlate-id unsupported right leaf at {}", step_index, path_to_string(path)));
        return (false, "invalid".to_string());
    }

    if left_present != right_present {
        errors.push(format!(
            "step {}: correlate-id leaf presence mismatch at {}",
            step_index, path_to_string(path)
        ));
        return (false, "failed".to_string());
    }

    let left_typed = left_val.as_ref().and_then(normalize_leaf);
    let right_typed = right_val.as_ref().and_then(normalize_leaf);

    match (left_typed, right_typed) {
        (Some(lv), Some(rv)) => {
            let l_type = lv["type"].as_str().unwrap().to_string();
            let r_type = rv["type"].as_str().unwrap().to_string();
            let l_val = lv["value"].as_str().unwrap().to_string();
            let r_val = rv["value"].as_str().unwrap().to_string();

            if l_type != r_type {
                errors.push(format!(
                    "step {}: correlate-id type mismatch at {}: left {} vs right {}",
                    step_index, path_to_string(path), l_type, r_type
                ));
                return (false, "failed".to_string());
            }

            let l_key = format!("{}:{}", l_type, l_val);
            let r_key = format!("{}:{}", r_type, r_val);

            if let Some(existing) = forward.get(&l_key) {
                if existing != &r_key {
                    errors.push(format!(
                        "step {}: forward conflict at {}: {} already mapped to {}, now {}",
                        step_index, path_to_string(path), l_key, existing, r_key
                    ));
                    return (false, "failed".to_string());
                }
            }

            if let Some(existing) = reverse.get(&r_key) {
                if existing != &l_key {
                    errors.push(format!(
                        "step {}: reverse conflict at {}: {} already mapped to {}, now {}",
                        step_index, path_to_string(path), r_key, existing, l_key
                    ));
                    return (false, "failed".to_string());
                }
            }

            if !forward.contains_key(&l_key) {
                forward.insert(l_key.clone(), r_key.clone());
            }
            if !reverse.contains_key(&r_key) {
                reverse.insert(r_key.clone(), l_key.clone());
            }

            let canonical = json!({"type": l_type, "value": l_val});
            let _ = set_at_path(left_obs, path, canonical.clone());
            let _ = set_at_path(right_obs, path, canonical);
            (true, "applied".to_string())
        }
        _ => {
            errors.push(format!(
                "step {}: correlate-id unsupported leaf at {}",
                step_index, path_to_string(path)
            ));
            (false, "invalid".to_string())
        }
    }
}

fn compare_observations(
    left: &Value,
    right: &Value,
    rules: &[Value],
    step_index: u64,
    forward_maps: &mut Vec<std::collections::HashMap<String, String>>,
    reverse_maps: &mut Vec<std::collections::HashMap<String, String>>,
    comparison_errors: &mut Vec<String>,
) -> Value {
    let mut applied_rules = Vec::new();
    let mut mismatch_info: Option<(String, String)> = None;

    let mut left_obs = left.clone();
    let mut right_obs = right.clone();

    let mut failed_rule_path: Option<String> = None;
    let mut excluded_paths: std::collections::HashSet<Vec<String>> = std::collections::HashSet::new();

    for (rule_idx, rule) in rules.iter().enumerate() {
        let kind = get_str(rule, "kind").unwrap_or("");
        let version = get_u64(rule, "version").unwrap_or(0);
        let scope = get_str(rule, "scope").unwrap_or("");
        let path_str = get_str(rule, "path").unwrap_or("");
        let path = parse_path(path_str).unwrap_or_else(|_| Vec::new());

        if kind == "exclude" {
            if scope != "result" && scope != "state" && scope != "effects" {
                continue;
            }
            let applied = apply_exclude_rule(&mut left_obs, scope, &path);
            let applied_r = apply_exclude_rule(&mut right_obs, scope, &path);
            let status = if applied || applied_r { "applied" } else { "skipped_missing_path" };
            let mut full_path = vec![scope.to_string()];
            full_path.extend(path.iter().cloned());
            excluded_paths.insert(full_path);
            applied_rules.push(json!({
                "id": get_str(rule, "id").unwrap_or(""),
                "version": version,
                "kind": "exclude",
                "scope": scope,
                "path": path_str,
                "status": status
            }));
        } else if kind == "correlate-id" {
            if scope != "trace" {
                continue;
            }
            let mut step_errors = Vec::new();
            let (ok, status) = apply_correlate_rule(
                &mut left_obs,
                &mut right_obs,
                &path,
                &mut forward_maps[rule_idx],
                &mut reverse_maps[rule_idx],
                &mut step_errors,
                step_index,
            );
            for e in step_errors {
                comparison_errors.push(e);
            }
            if !ok && failed_rule_path.is_none() {
                failed_rule_path = Some(path_str.to_string());
            }
            applied_rules.push(json!({
                "id": get_str(rule, "id").unwrap_or(""),
                "version": version,
                "kind": "correlate-id",
                "scope": scope,
                "path": path_str,
                "status": status
            }));
        }
    }

    if let Some((step, p)) = first_mismatch(&left_obs, &right_obs, &Vec::new(), &excluded_paths) {
        mismatch_info = Some((step, p));
    }

    if let Some(p) = failed_rule_path {
        mismatch_info = Some((step_index.to_string(), p));
    }

    let mismatch_json = mismatch_info.as_ref().map(|(_s, p)| json!({"step": step_index, "path": p}));
    let status = if mismatch_info.is_some() || applied_rules.iter().any(|r| r["status"] == "failed" || r["status"] == "invalid") { "mismatch" } else { "pass" };

    json!({
        "left": left,
        "right": right,
        "compared_left": left_obs,
        "compared_right": right_obs,
        "rules": applied_rules,
        "mismatch": mismatch_json,
        "status": status
    })
}

fn compare(left_raw: &Value, right_raw: &Value, rules_raw: Option<&Value>) -> Value {
    let mut errors = Vec::new();

    let left_schema = get_u64(left_raw, "schema_version");
    let right_schema = get_u64(right_raw, "schema_version");
    if left_schema != Some(1) {
        errors.push("left report schema_version must be 1".to_string());
    }
    if right_schema != Some(1) {
        errors.push("right report schema_version must be 1".to_string());
    }

    let left_case = get_str(left_raw, "case_id");
    let right_case = get_str(right_raw, "case_id");
    if left_case.is_none() {
        errors.push("left report missing case_id".to_string());
    }
    if right_case.is_none() {
        errors.push("right report missing case_id".to_string());
    }
    if left_case != right_case {
        errors.push("case_id mismatch between left and right".to_string());
    }

    let left_status = get_str(left_raw, "status");
    let right_status = get_str(right_raw, "status");
    if left_status != Some("pass") {
        errors.push("left report status must be pass".to_string());
    }
    if right_status != Some("pass") {
        errors.push("right report status must be pass".to_string());
    }

    let left_obs_opt = left_raw.get("observations").and_then(|o| o.as_array());
    let right_obs_opt = right_raw.get("observations").and_then(|o| o.as_array());
    if left_obs_opt.is_none() {
        errors.push("left report missing observations array".to_string());
    }
    if right_obs_opt.is_none() {
        errors.push("right report missing observations array".to_string());
    }

    let empty_vec = Vec::new();
    let left_obs = left_obs_opt.unwrap_or(&empty_vec);
    let right_obs = right_obs_opt.unwrap_or(&empty_vec);

    if left_obs.len() != right_obs.len() {
        errors.push(format!("observation count mismatch: left {} vs right {}", left_obs.len(), right_obs.len()));
    }

    let mut rules = Vec::new();
    if let Some(rules_val) = rules_raw {
        let rules_schema = get_u64(rules_val, "schema_version");
        if rules_schema != Some(1) {
            errors.push("rules schema_version must be 1".to_string());
        }
        if let Some(arr) = rules_val.get("rules").and_then(|r| r.as_array()) {
            let mut seen_ids = std::collections::HashSet::new();
            for rule in arr {
                let kind = get_str(rule, "kind").unwrap_or("");
                let version = get_u64(rule, "version").unwrap_or(0);
                let scope = get_str(rule, "scope").unwrap_or("");
                let path_str = get_str(rule, "path").unwrap_or("");
                let id = get_str(rule, "id").unwrap_or("");
                if kind != "exclude" && kind != "correlate-id" {
                    errors.push(format!("unsupported rule kind: {}", kind));
                    continue;
                }
                if version != 1 {
                    errors.push(format!("unsupported rule version: {}", version));
                    continue;
                }
                if id.is_empty() {
                    errors.push("rule missing id".to_string());
                    continue;
                }
                if !seen_ids.insert(id.to_string()) {
                    errors.push(format!("duplicate rule id: {}", id));
                    continue;
                }
                if kind == "exclude" {
                    if scope != "result" && scope != "state" && scope != "effects" {
                        errors.push(format!("exclude rule scope must be result, state, or effects: {}", scope));
                        continue;
                    }
                    if path_str.is_empty() {
                        errors.push("exclude rule missing path".to_string());
                        continue;
                    }
                    if parse_path(path_str).is_err() {
                        errors.push(format!("exclude rule invalid path: {}", path_str));
                        continue;
                    }
                } else if kind == "correlate-id" {
                    if scope != "trace" {
                        errors.push(format!("correlate-id rule scope must be trace: {}", scope));
                        continue;
                    }
                    if path_str.is_empty() {
                        errors.push("correlate-id rule missing path".to_string());
                        continue;
                    }
                    if parse_path(path_str).is_err() {
                        errors.push(format!("correlate-id rule invalid path: {}", path_str));
                        continue;
                    }
                    let parsed = parse_path(path_str).unwrap();
                    if parsed.is_empty() {
                        errors.push("correlate-id rule path must not be empty".to_string());
                        continue;
                    }
                    let first = parsed[0].as_str();
                    if first != "state" && first != "result" && first != "effects" {
                        errors.push(format!("correlate-id rule path must begin with /state, /result or /effects: {}", path_str));
                        continue;
                    }
                }
                rules.push(rule.clone());
            }
            let mut normalized_paths: Vec<(String, Vec<String>)> = Vec::new();
            for rule in &rules {
                let kind = get_str(rule, "kind").unwrap_or("");
                let scope = get_str(rule, "scope").unwrap_or("");
                let path_str = get_str(rule, "path").unwrap_or("");
                let parsed = parse_path(path_str).unwrap_or_else(|_| Vec::new());
                let normalized = if kind == "exclude" {
                    let mut p = vec![scope.to_string()];
                    p.extend(parsed.iter().cloned());
                    p
                } else {
                    parsed
                };
                normalized_paths.push((get_str(rule, "id").unwrap_or("").to_string(), normalized));
            }
            for i in 0..normalized_paths.len() {
                for j in (i + 1)..normalized_paths.len() {
                    let (id_a, path_a) = &normalized_paths[i];
                    let (id_b, path_b) = &normalized_paths[j];
                    let overlap = path_a.len() >= path_b.len() && path_a[..path_b.len()] == path_b[..]
                        || path_b.len() >= path_a.len() && path_b[..path_a.len()] == path_a[..];
                    if overlap {
                        errors.push(format!("overlapping exclusion/correlation paths: {} and {}", id_a, id_b));
                    }
                }
            }
        } else {
            errors.push("rules missing rules array".to_string());
        }
    }

    let mut step_results = Vec::new();
    let mut first_fail_step: Option<u64> = None;
    let mut first_fail_path: Option<String> = None;
    let mut comparison_errors_all = Vec::new();

    let n = left_obs.len().min(right_obs.len());
    let mut forward_maps: Vec<std::collections::HashMap<String, String>> = Vec::new();
    let mut reverse_maps: Vec<std::collections::HashMap<String, String>> = Vec::new();
    for _ in 0..rules.len() {
        forward_maps.push(std::collections::HashMap::new());
        reverse_maps.push(std::collections::HashMap::new());
    }

    for i in 0..n {
        let lo = &left_obs[i];
        let ro = &right_obs[i];

        let l_schema = get_u64(lo, "schema_version");
        let r_schema = get_u64(ro, "schema_version");
        if l_schema != Some(1) {
            errors.push(format!("left observation {} schema_version must be 1", i));
        }
        if r_schema != Some(1) {
            errors.push(format!("right observation {} schema_version must be 1", i));
        }

        let l_case = get_str(lo, "case_id");
        let r_case = get_str(ro, "case_id");
        if l_case.is_none() {
            errors.push(format!("left observation {} missing case_id", i));
        }
        if r_case.is_none() {
            errors.push(format!("right observation {} missing case_id", i));
        }
        if l_case.is_some() && r_case.is_some() && l_case != r_case {
            errors.push(format!("observation {} case_id mismatch between left and right", i));
        }
        if l_case.is_some() && l_case.unwrap().is_empty() {
            errors.push(format!("left observation {} empty case_id", i));
        }
        if r_case.is_some() && r_case.unwrap().is_empty() {
            errors.push(format!("right observation {} empty case_id", i));
        }
        if l_case.is_some() && l_case.unwrap() != left_case.unwrap_or("") {
            errors.push(format!("left observation {} case_id does not match report case_id", i));
        }
        if r_case.is_some() && r_case.unwrap() != right_case.unwrap_or("") {
            errors.push(format!("right observation {} case_id does not match report case_id", i));
        }

        let l_idx = get_u64(lo, "step_index");
        let r_idx = get_u64(ro, "step_index");
        if l_idx != Some(i as u64) {
            errors.push(format!("left observation {} has step_index {}, expected {}", i, l_idx.unwrap_or(0), i));
        }
        if r_idx != Some(i as u64) {
            errors.push(format!("right observation {} has step_index {}, expected {}", i, r_idx.unwrap_or(0), i));
        }

        for (side, obs) in [("left", lo), ("right", ro)] {
            if obs.get("input").is_none() {
                errors.push(format!("{} observation {} missing input", side, i));
            }
            if obs.get("result").is_none() {
                errors.push(format!("{} observation {} missing result", side, i));
            }
            if obs.get("error").is_none() {
                errors.push(format!("{} observation {} missing error", side, i));
            }
            if obs.get("state").is_none() {
                errors.push(format!("{} observation {} missing state", side, i));
            }
            if !obs.get("effects").map(|v| v.is_array()).unwrap_or(false) {
                errors.push(format!("{} observation {} missing effects array", side, i));
            }
        }

        let mut comparison_errors = Vec::new();
        let step_result = compare_observations(
            lo,
            ro,
            &rules,
            i as u64,
            &mut forward_maps,
            &mut reverse_maps,
            &mut comparison_errors,
        );
        comparison_errors_all.extend(comparison_errors.iter().cloned());

        let step_status = step_result["status"].as_str().unwrap_or("invalid").to_string();
        if step_status == "mismatch" && first_fail_step.is_none() {
            first_fail_step = Some(i as u64);
            first_fail_path = step_result["mismatch"]["path"].as_str().map(|s| s.to_string());
        }
        step_results.push(json!({
            "step_index": i,
            "status": step_status,
            "mismatch": step_result["mismatch"],
            "rules": step_result["rules"],
            "left": step_result["left"],
            "right": step_result["right"],
            "compared_left": step_result["compared_left"],
            "compared_right": step_result["compared_right"]
        }));
    }

    let overall_status = if !errors.is_empty() {
        "invalid"
    } else if first_fail_step.is_some() {
        "mismatch"
    } else {
        "pass"
    };

    json!({
        "status": overall_status,
        "case_id": left_case.unwrap_or(""),
        "errors": errors,
        "comparison_errors": comparison_errors_all,
        "first_fail_step": first_fail_step,
        "first_fail_path": first_fail_path,
        "steps": step_results,
        "raw_left": left_raw,
        "raw_right": right_raw,
        "rules": rules
    })
}
