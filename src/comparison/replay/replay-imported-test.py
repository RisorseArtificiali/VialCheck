#!/usr/bin/env python3
"""Replay one imported test case through the BIR, Wasmtime, and Endive engines."""

import argparse
import copy
import json
from pathlib import Path
import subprocess
import sys

import engine_calls


U32_MAX = 2**32 - 1
RUNTIMES = ("bir", "wasmtime", "endive")


class InvalidInput(ValueError):
    pass


class RuntimeErrorDuringReplay(RuntimeError):
    pass


def _is_uint32(value):
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= U32_MAX


def _require_uint32(value, description):
    if not _is_uint32(value):
        raise InvalidInput(f"{description} must be an unsigned 32-bit integer")
    return value


def _require_object(value, description):
    if not isinstance(value, dict):
        raise InvalidInput(f"{description} must be an object")
    return value


def _require_array(value, description):
    if not isinstance(value, list):
        raise InvalidInput(f"{description} must be an array")
    return value


def _require_string(value, description):
    if not isinstance(value, str) or not value:
        raise InvalidInput(f"{description} must be a non-empty string")
    return value


def _load_report(path, case_id):
    try:
        with open(path, "r", encoding="utf-8") as report_file:
            report = json.load(report_file)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise InvalidInput(f"cannot read import report: {error}") from error

    report = _require_object(report, "import report")
    if report.get("schema_version", report.get("version")) != 1:
        raise InvalidInput("import report must have version 1")
    if "schema_version" in report and "version" in report:
        if report["schema_version"] != 1 or report["version"] != 1:
            raise InvalidInput("import report must have version 1")

    scenarios = _require_array(report.get("scenarios"), "report.scenarios")
    matching = [
        scenario
        for scenario in scenarios
        if isinstance(scenario, dict) and scenario.get("id") == case_id
    ]
    if len(matching) != 1:
        raise InvalidInput(f"expected exactly one scenario for case_id {case_id!r}")

    scenario = matching[0]
    initial_state = _require_object(scenario.get("initial_state"), "scenario.initial_state")
    initial_value = _require_uint32(initial_state.get("value"), "scenario.initial_state.value")

    steps = _require_array(scenario.get("steps"), "scenario.steps")
    if not steps:
        raise InvalidInput("scenario.steps must not be empty")

    validated_steps = []
    for step_index, step in enumerate(steps):
        step = _require_object(step, f"scenario.steps[{step_index}]")
        request = _require_array(step.get("input"), f"scenario.steps[{step_index}].input")
        if len(request) != 1:
            raise InvalidInput(f"scenario.steps[{step_index}].input must contain one request")
        original_request = request
        _require_array(original_request, f"scenario.steps[{step_index}].input request")
        for argument_index, argument in enumerate(original_request):
            _require_uint32(
                argument,
                f"scenario.steps[{step_index}].input request argument {argument_index}",
            )

        replies = _require_array(step.get("replies"), f"scenario.steps[{step_index}].replies")
        if len(replies) != 1:
            raise InvalidInput(f"scenario.steps[{step_index}].replies must contain one reply")
        reply = _require_object(replies[0], f"scenario.steps[{step_index}].replies[0]")
        for field in ("service", "operation"):
            _require_string(reply.get(field), f"scenario.steps[{step_index}].replies[0].{field}")
        arguments = _require_array(
            reply.get("arguments"), f"scenario.steps[{step_index}].replies[0].arguments"
        )
        for argument_index, argument in enumerate(arguments):
            _require_uint32(
                argument,
                f"scenario.steps[{step_index}].replies[0].arguments[{argument_index}]",
            )
        if "reply" not in reply:
            raise InvalidInput(f"scenario.steps[{step_index}].replies[0].reply is required")

        if arguments != original_request:
            raise InvalidInput("recorded arguments do not match original request")
        _require_uint32(reply.get("reply"), "recorded reply")
        validated_steps.append(
            {
                "input": copy.deepcopy(original_request),
                "reply": copy.deepcopy(reply),
            }
        )

    expected_value = _require_uint32(scenario.get("expected_value"), "scenario.expected_value")
    return {
        "case_id": case_id,
        "initial_value": initial_value,
        "steps": validated_steps,
        "expected_value": expected_value,
    }


def _write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as output_file:
        json.dump(value, output_file, indent=2, sort_keys=True)
        output_file.write("\n")


def _observation(case_id, step_index, request, result, reply):
    return {
        "schema_version": 1,
        "case_id": case_id,
        "step_index": step_index,
        "input": copy.deepcopy(request),
        "result": {"value": result},
        "error": None,
        "state": {"value": result},
        "effects": [copy.deepcopy(reply)],
    }


def _engine_report(case_id, observations):
    return {
        "schema_version": 1,
        "case_id": case_id,
        "status": "pass",
        "observations": observations,
    }


def _encode_wasmtime_argument(value):
    return value - 2**32 if value >= 2**31 else value


def _run_engine(runtime, executable, pair, case, output, case_id):
    state = case["initial_value"]
    observations = []
    receipts = []
    evidence_subdir = output / runtime
    evidence_subdir.mkdir(parents=True, exist_ok=True)

    for step_index, step in enumerate(case["steps"]):
        runtime_state = state
        runtime_argument = step["reply"]["reply"]
        if runtime == "wasmtime":
            runtime_state = _encode_wasmtime_argument(runtime_state)
            runtime_argument = _encode_wasmtime_argument(runtime_argument)
        label = f"step-{step_index}"
        try:
            result, receipt = engine_calls.call_engine(
                runtime,
                executable,
                pair,
                runtime_state,
                runtime_argument,
                evidence_subdir,
                label,
            )
        except Exception as error:
            receipt = {"error": str(error), "runtime": runtime, "step_index": step_index}
            receipts.append(receipt)
            _write_json(evidence_subdir / f"step-{step_index}-receipt.json", receipt)
            raise RuntimeErrorDuringReplay(
                f"{runtime} step {step_index} could not be executed: {error}"
            ) from error

        receipts.append(receipt)
        _write_json(evidence_subdir / f"step-{step_index}-receipt.json", receipt)
        if not _is_uint32(result):
            raise RuntimeErrorDuringReplay(
                f"{runtime} step {step_index} failed: {receipt.get('error', 'invalid result')}"
            )
        observations.append(_observation(case_id, step_index, step["input"], result, step["reply"]))
        state = result

    report = _engine_report(case_id, observations)
    report_path = evidence_subdir / "report.json"
    _write_json(report_path, report)
    _write_json(evidence_subdir / "receipts.json", receipts)
    return report, report_path, receipts


def _compare(comparator, expected_path, actual_path, evidence_dir):
    try:
        completed = subprocess.run(
            [str(comparator), str(expected_path), str(actual_path)],
            check=False,
            capture_output=True,
            text=True,
        )
    except OSError as error:
        raise RuntimeErrorDuringReplay(f"comparator could not be executed: {error}") from error

    raw_output = {
        "returncode": completed.returncode,
        "stdout": completed.stdout,
        "stderr": completed.stderr,
    }
    _write_json(evidence_dir / "comparator-result.json", raw_output)
    try:
        comparison = json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeErrorDuringReplay(
            f"Replay returned invalid JSON: {completed.stdout!r}"
        ) from exc
    if not isinstance(comparison, dict):
        raise RuntimeErrorDuringReplay(
            f"Replay returned non-dict JSON: {comparison!r}"
        )
    status = comparison.get("status")
    if (completed.returncode, status) not in ((0, "pass"), (1, "mismatch")):
        raise RuntimeErrorDuringReplay(
            "Unexpected replay result: "
            f"returncode={completed.returncode}, status={status!r}"
        )
    if status == "mismatch":
        first_fail_step = comparison.get("first_fail_step")
        if not isinstance(first_fail_step, int) or first_fail_step < 0:
            raise RuntimeErrorDuringReplay(
                "Mismatch result missing valid first_fail_step"
            )
        first_fail_path = comparison.get("first_fail_path")
        if not isinstance(first_fail_path, str) or not first_fail_path:
            raise RuntimeErrorDuringReplay(
                "Mismatch result missing nonempty first_fail_path"
            )
    return comparison, raw_output

def _first_failure(comparison):
    first_fail_step = comparison.get("first_fail_step")
    first_fail_path = comparison.get("first_fail_path")
    if first_fail_step is None or first_fail_path is None:
        differences = comparison.get("differences")
        if isinstance(differences, list) and differences:
            difference = differences[0]
            if isinstance(difference, dict):
                first_fail_step = difference.get("step_index", difference.get("step"))
                first_fail_path = difference.get("path")
    return first_fail_step, first_fail_path


def replay(args):
    case = _load_report(args.report, args.case_id)
    output = Path(args.output)
    try:
        output.mkdir(parents=True, exist_ok=False)
    except OSError as error:
        raise InvalidInput(f"cannot create new output directory: {error}") from error
    pair = Path(args.pair)
    executables = {
        "bir": args.compiler,
        "wasmtime": args.wasmtime,
        "endive": args.endive,
    }

    engine_results = {}
    reports = {}
    receipts = {}
    for runtime in RUNTIMES:
        try:
            report, report_path, runtime_receipts = _run_engine(
                runtime, executables[runtime], pair, case, output, args.case_id
            )
        except InvalidInput as error:
            engine_results[runtime] = {"status": "invalid", "error": str(error)}
            return {
                "case_id": args.case_id,
                "status": "invalid",
                "results": engine_results,
                "first_fail_step": None,
                "first_fail_path": None,
            }, 2
        except RuntimeErrorDuringReplay as error:
            engine_results[runtime] = {"status": "runtime_error", "error": str(error)}
            _write_json(output / f"{runtime}-error.json", {"error": str(error)})
            return {
                "case_id": args.case_id,
                "status": "runtime_error",
                "results": engine_results,
                "first_fail_step": None,
                "first_fail_path": None,
            }, 2
        reports[runtime] = report
        receipts[runtime] = runtime_receipts
        engine_results[runtime] = {
            "status": "pass",
            "report": str(report_path),
            "receipts": len(runtime_receipts),
        }

    bir_report = reports["bir"]
    expected = copy.deepcopy(bir_report)
    if not expected["observations"]:
        raise InvalidInput("BIR replay produced no observations")
    expected["observations"][-1]["result"]["value"] = case["expected_value"]
    expected_path = output / "expected.json"
    _write_json(expected_path, expected)

    aggregate_status = "pass"
    first_fail_step = None
    first_fail_path = None
    for runtime in RUNTIMES:
        actual_path = output / runtime / "report.json"
        comparison_dir = output / runtime / "comparison"
        comparison_dir.mkdir(parents=True, exist_ok=True)
        try:
            comparison, raw = _compare(args.comparator, expected_path, actual_path, comparison_dir)
        except RuntimeErrorDuringReplay as error:
            engine_results[runtime] = {"status": "runtime_error", "error": str(error)}
            aggregate_status = "runtime_error"
            first_fail_step = None
            first_fail_path = None
            return {
                "case_id": args.case_id,
                "status": aggregate_status,
                "results": engine_results,
                "first_fail_step": first_fail_step,
                "first_fail_path": first_fail_path,
            }, 2

        engine_results[runtime]["comparison"] = comparison
        engine_results[runtime]["comparator"] = raw
        if comparison["status"] == "mismatch":
            if first_fail_step is None or comparison["first_fail_step"] < first_fail_step:
                aggregate_status = "mismatch"
                first_fail_step, first_fail_path = _first_failure(comparison)
            engine_results[runtime]["status"] = "mismatch"

    return {
        "case_id": args.case_id,
        "status": aggregate_status,
        "results": engine_results,
        "first_fail_step": first_fail_step,
        "first_fail_path": first_fail_path,
    }, 0 if aggregate_status == "pass" else 1


def _parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report")
    parser.add_argument("pair")
    parser.add_argument("compiler")
    parser.add_argument("wasmtime")
    parser.add_argument("endive")
    parser.add_argument("comparator")
    parser.add_argument("output")
    parser.add_argument("--case-id", required=True)
    return parser


def main(argv=None):
    args = _parser().parse_args(argv)
    try:
        aggregate, return_code = replay(args)
    except InvalidInput as error:
        aggregate = {
            "case_id": args.case_id,
            "status": "invalid",
            "results": {},
            "first_fail_step": None,
            "first_fail_path": None,
            "error": str(error),
        }
        return_code = 2
    if return_code in (0, 1):
        _write_json(Path(args.output) / "aggregate.json", aggregate)
    print(json.dumps(aggregate, sort_keys=True))
    return return_code


if __name__ == "__main__":
    sys.exit(main())
