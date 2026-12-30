import argparse, json, subprocess, sys
from pathlib import Path

def load_json(p):
    with open(p, 'r', encoding='utf-8') as f:
        return json.load(f)

def normalize_reference(ref):
    case_id = ref.get('case_id')
    obs = ref.get('observations')
    if not isinstance(case_id, str) or not isinstance(obs, list):
        raise ValueError('invalid reference')
    records = []
    for i, o in enumerate(obs):
        if not isinstance(o, dict) or not {"request_id", "seq", "state", "delivery_code", "result", "error"}.issubset(o):
            raise ValueError('invalid reference observation')
        state = o.get('state')
        if not isinstance(state, dict) or 'value' not in state:
            raise ValueError('invalid reference state')
        records.append({
            'schema_version': 1,
            'case_id': case_id,
            'step_index': i,
            'input': [o.get('seq')],
            'result': {'value': o.get('result'), 'delivery_code': o.get('delivery_code')},
            'error': o.get('error'),
            'state': {'value': state.get('value')},
            'effects': [{'request_id': o.get('request_id'), 'seq': o.get('seq')}],
        })
    return records

def normalize_report_runtime(rt, case_id):
    obs = rt.get('observations')
    if not isinstance(obs, list):
        raise ValueError('invalid report observations')
    records = []
    for i, o in enumerate(obs):
        if not isinstance(o, dict) or not {"request_id", "seq", "state", "delivery_code", "result", "error"}.issubset(o):
            raise ValueError('invalid report observation')
        records.append({
            'schema_version': 1,
            'case_id': case_id,
            'step_index': i,
            'input': [o.get('seq')],
            'result': {'value': o.get('result'), 'delivery_code': o.get('delivery_code')},
            'error': o.get('error'),
            'state': {'value': o.get('state')},
            'effects': [{'request_id': o.get('request_id'), 'seq': o.get('seq')}],
        })
    return records

def main():
    ap = argparse.ArgumentParser(description='Compare native replay traces to reference via comparator.')
    ap.add_argument('reference')
    ap.add_argument('report')
    ap.add_argument('comparator')
    ap.add_argument('output_dir')
    ap.add_argument('rules', nargs='?', default=None)
    args = ap.parse_args()

    ref_path = Path(args.reference)
    report_path = Path(args.report)
    out_dir = Path(args.output_dir)
    rules_path = Path(args.rules) if args.rules else None

    try:
        ref = load_json(ref_path)
        report = load_json(report_path)
    except Exception as e:
        print(json.dumps({'status': 'error', 'error': f'failed to load inputs: {e}'}), file=sys.stderr)
        return 2

    if not isinstance(ref, dict) or ref.get('status') != 'pass':
        print(json.dumps({'status': 'error', 'error': 'reference status not pass'}), file=sys.stderr)
        return 2
    if not isinstance(report, dict) or report.get('status') != 'pass':
        print(json.dumps({'status': 'error', 'error': 'report status not pass'}), file=sys.stderr)
        return 2

    paths = report.get('paths')
    if not isinstance(paths, list):
        print(json.dumps({'status': 'error', 'error': 'report missing paths'}), file=sys.stderr)
        return 2

    engines = [p.get('runtime') for p in paths if isinstance(p, dict)]
    expected_engines = ['bir', 'wasmtime', 'endive']
    if len(paths) != 3 or sorted(engines) != sorted(expected_engines) or len(set(engines)) != 3:
        print(json.dumps({'status': 'error', 'error': 'report must contain exactly the three named engines with no duplicates'}), file=sys.stderr)
        return 2

    for p in paths:
        if not isinstance(p, dict) or p.get('status') != 'pass':
            print(json.dumps({'status': 'error', 'error': 'engine status not pass'}), file=sys.stderr)
            return 2

    try:
        ref_records = normalize_reference(ref)
    except Exception as e:
        print(json.dumps({'status': 'error', 'error': f'invalid reference: {e}'}), file=sys.stderr)
        return 2

    case_id = ref.get('case_id')

    try:
        out_dir.mkdir(parents=True, exist_ok=True)
    except Exception as e:
        print(json.dumps({'status': 'error', 'error': f'cannot create output dir: {e}'}), file=sys.stderr)
        return 2

    try:
        (out_dir / 'reference.json').write_text(ref_path.read_text(encoding='utf-8'), encoding='utf-8')
        (out_dir / 'report.json').write_text(report_path.read_text(encoding='utf-8'), encoding='utf-8')
    except Exception as e:
        print(json.dumps({'status': 'error', 'error': f'failed to preserve raw inputs: {e}'}), file=sys.stderr)
        return 2

    if rules_path is not None and not rules_path.exists():
        print(json.dumps({'status': 'error', 'error': 'rules file not found'}), file=sys.stderr)
        return 2

    overall_ok = True
    all_results = {}
    for p in paths:
        runtime = p.get('runtime')
        try:
            obs_records = normalize_report_runtime(p, case_id)
        except Exception as e:
            print(json.dumps({'status': 'error', 'error': f'invalid report runtime {runtime}: {e}'}), file=sys.stderr)
            return 2

        expected_path = out_dir / f'expected.{runtime}.json'
        observed_path = out_dir / f'observed.{runtime}.json'
        expected_path.write_text(json.dumps({'schema_version': 1, 'case_id': case_id, 'status': 'pass', 'observations': ref_records}, indent=2), encoding='utf-8')
        observed_path.write_text(json.dumps({'schema_version': 1, 'case_id': case_id, 'status': 'pass', 'observations': obs_records}, indent=2), encoding='utf-8')

        argv = [args.comparator, str(expected_path), str(observed_path)]
        if rules_path is not None:
            argv.append(str(rules_path))

        try:
            proc = subprocess.run(argv, capture_output=True, text=True)
        except Exception as e:
            print(json.dumps({'status': 'error', 'error': f'comparator unavailable: {e}'}), file=sys.stderr)
            return 2

        (out_dir / f'comparator.{runtime}.stdout.json').write_text(proc.stdout, encoding='utf-8')
        if proc.stderr:
            (out_dir / f'comparator.{runtime}.stderr.txt').write_text(proc.stderr, encoding='utf-8')

        try:
            result = json.loads(proc.stdout) if proc.stdout.strip() else {}
        except Exception:
            result = {'status': 'error', 'raw_stdout': proc.stdout}

        all_results[runtime] = {'returncode': proc.returncode, 'stdout': result, 'stderr': proc.stderr}

        if proc.returncode != 0:
            overall_ok = False

    summary = {'status': 'pass' if overall_ok else 'fail', 'results': all_results}
    (out_dir / 'summary.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')

    return 0 if overall_ok else 1

if __name__ == '__main__':
    sys.exit(main())
