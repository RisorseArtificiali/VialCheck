import sys
ev = sys.argv[1]
def read(p):
    with open(p) as f:
        return f.read().strip()
def words(s):
    return s.split()
def unpack(w):
    return (w & 0xff, (w >> 8) & 0xff, (w >> 16) & 0xff, (w >> 24) & 0xff, (w >> 32) & 0xff, (w >> 40) & 0xff, (w >> 48) & 0xff, (w >> 56) & 0xff)
def lean_row(tsv, step):
    for line in tsv.splitlines():
        parts = line.split('\t')
        if parts and parts[0] == str(step):
            return parts
    raise SystemExit(f'missing Lean row {step}')
trace = open(ev + '/trace.tsv').read()
over = open(ev + '/overspend.tsv').read()
base_rows = {0:(10,0,0,0,17,0),1:(8,2,1,1,18,1),2:(8,2,1,1,19,1),3:(8,2,0,0,33,2),4:(6,4,2,2,35,1),5:(6,4,2,2,35,0),6:(6,4,2,2,35,0),7:(6,4,0,0,36,3),8:(6,4,0,0,36,0),10:(8,2,0,0,33,0),11:(8,2,0,0,37,0),12:(10,2,0,0,33,0),13:(1,11,2,2,34,1),14:(6,4,2,2,35,0),15:(6,4,0,0,37,0)}
extra_bytes = {1:(33,17),2:(1,17),3:(1,17),4:(33,34),7:(1,34),13:(145,34)}
for n in list(range(9)) + list(range(10, 16)):
    wt = words(read(f'{ev}/wasmtime-{n}'))
    en = words(read(f'{ev}/endive-{n}'))
    bi = words(read(f'{ev}/bir-{n}'))
    if not (len(wt) == 1 and len(en) == 1 and len(bi) == 1):
        raise SystemExit(f'selector {n}: expected single decimal word')
    if not (wt[0] == en[0] == bi[0]):
        raise SystemExit(f'selector {n}: runtime mismatch {wt} {en} {bi}')
    w = int(wt[0])
    remaining, spent, branch, seq, phase_byte, effect_kind, byte6, byte7 = unpack(w)
    phase = phase_byte & 0x0f
    expected = base_rows[n] + extra_bytes.get(n, (0, 0))
    if unpack(w) != expected:
        raise SystemExit(f"selector {n}: expected {expected}, observed {unpack(w)}")
    if n <= 8:
        row = lean_row(trace, n)
        l_remaining, l_spent, l_branch, l_seq, l_acc = row[1], row[2], row[3], row[4], row[5]
        if int(l_remaining) != remaining: raise SystemExit(f'selector {n}: remaining mismatch')
        if int(l_spent) != spent: raise SystemExit(f'selector {n}: spent mismatch')
        def norm(raw):
            if raw == '-1': return 0
            if raw == '0': return 1
            if raw == '1': return 2
            raise SystemExit(f'selector {n}: bad raw {raw}')
        if norm(l_branch) != branch: raise SystemExit(f'selector {n}: branch mismatch')
        if norm(l_seq) != seq: raise SystemExit(f'selector {n}: seq mismatch')
    elif 10 <= n <= 11:
        row = lean_row(over, n - 9)
        l_remaining, l_spent, l_branch, l_seq, l_acc = row[1], row[2], row[3], row[4], row[5]
        if int(l_remaining) != remaining: raise SystemExit(f'selector {n}: remaining mismatch')
        if int(l_spent) != spent: raise SystemExit(f'selector {n}: spent mismatch')
        def norm(raw):
            if raw == '-1': return 0
            if raw == '0': return 1
            if raw == '1': return 2
            raise SystemExit(f'selector {n}: bad raw {raw}')
        if norm(l_branch) != branch: raise SystemExit(f'selector {n}: branch mismatch')
        if norm(l_seq) != seq: raise SystemExit(f'selector {n}: seq mismatch')
    if n == 7:
        if phase != 4 or effect_kind != 3: raise SystemExit('selector 7: expected Completed/Resumed')
    if n == 8:
        if phase != 4 or effect_kind != 0: raise SystemExit('selector 8: expected Completed/no effect')
    if n == 11:
        if remaining != 8 or spent != 2 or effect_kind != 0: raise SystemExit('selector 11: expected remaining8 spent2 no effect')
    if n == 13:
        if remaining != 1 or spent != 11 or effect_kind != 1: raise SystemExit('selector 13: expected remaining1 spent11 delivery')
    if n == 14:
        if phase != 3: raise SystemExit('selector 14: expected Waiting')
    if n == 15:
        if phase != 5: raise SystemExit('selector 15: expected Failed')
rows = [l.split('\t') for l in over.splitlines() if l.strip()]
last = rows[-1]
if last[1] != '8' or last[2] != '2' or last[5] != '0':
    raise SystemExit('overspend last row: expected remaining8 spent2 rejected')
