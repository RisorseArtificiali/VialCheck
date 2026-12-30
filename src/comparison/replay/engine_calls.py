import subprocess
from pathlib import Path


def _u64(value):
    return int(value) & 0xFFFFFFFFFFFFFFFF


def _pack(state, code, live_calls):
    return (_u64(state) & 0xFFFFFFFF) | ((_u64(code) & 0x1FFFF) << 32) | ((_u64(live_calls) & 0xFFFFFFFFFFFFFFFF) << 49)


def decode_delivery(packed):
    packed = _u64(packed)
    state = packed & 0xFFFFFFFF
    high = packed >> 32
    code = high & 0x1FFFF
    live_calls = high >> 17
    return state, code, live_calls


def _parse_stdout(stdout):
    text = stdout.strip()
    if not text:
        return None, 'empty stdout'
    if not text.isascii() or not text.isdigit():
        return None, 'non-decimal stdout'
    try:
        packed = int(text, 10)
    except ValueError:
        return None, 'non-decimal stdout'
    if packed < 0 or packed >= 2**64:
        return None, 'packed value out of range'
    return packed, None


def call_engine(runtime, executable, pair, state, code, directory, label):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    stdout_path = directory / f'{label}.stdout'
    stderr_path = directory / f'{label}.stderr'
    pair = Path(pair)
    if runtime == 'bir':
        command = [executable, '--vialcheck-bir', str(pair / 'consume.bir'), 'consume', str(state), str(code)]
    elif runtime == 'wasmtime':
        command = [executable, 'run', '--invoke', 'consume', str(pair / 'consume.wasm'), str(state), str(code)]
    elif runtime == 'endive':
        command = [executable, str(pair / 'consume.wasm'), 'consume', str(state), str(code)]
    else:
        return None, {'command': None, 'exit_code': None, 'error': 'unknown runtime %r' % (runtime,), 'stdout': str(stdout_path), 'stderr': str(stderr_path)}

    receipt = {'command': command, 'exit_code': None, 'error': None, 'stdout': str(stdout_path), 'stderr': str(stderr_path)}
    try:
        proc = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except OSError as exc:
        receipt['error'] = 'OSError: %s' % exc
        stdout_path.write_text('')
        stderr_path.write_text(str(exc))
        return None, receipt

    receipt['exit_code'] = proc.returncode
    stdout_path.write_text(proc.stdout)
    stderr_path.write_text(proc.stderr)

    if proc.returncode != 0:
        receipt['error'] = 'exit code %d' % proc.returncode
        return None, receipt

    packed, err = _parse_stdout(proc.stdout)
    if err is not None:
        receipt['error'] = err
        return None, receipt

    return packed, receipt
