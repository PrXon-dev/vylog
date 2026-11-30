import subprocess, re, ctypes, sys, os
k32 = ctypes.windll.kernel32
ROOT = r'D:\Coding\System\VylogNew'
VY = os.path.join(ROOT, 'src', 'vylog.exe')

def run(args, cpu=2):
    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         cwd=ROOT, creationflags=subprocess.CREATE_NEW_PROCESS_GROUP)
    h = k32.OpenProcess(0x1F0FFF, False, p.pid)
    if h:
        k32.SetProcessAffinityMask(h, 1 << cpu); k32.CloseHandle(h)
    return p.communicate()[0].decode('utf-8', 'ignore')

CASES = sys.argv[1:] or ['sumbig', 'bizbig', 'stream', 'matmul', 'nsieve']
R = 5

def one(extra, case):
    o = run([VY] + extra + ['-f', os.path.join('bench_big', case + '.vy')])
    m = re.search(r'kernel wall \(ns\):\s*(\d+)', o)
    out = re.search(r'^  output:(.*)$', o, re.M)
    return (int(m.group(1)) if m else None), (out.group(1).strip() if out else None)

print(f'{"case":<8}{"base ms":>10}{"unroll ms":>11}{"gain":>8}   outputs')
tb = tu = 0
for c in CASES:
    b, u = [], []
    ob = ou = None
    for r in range(R):
        t, o = one([], c)
        if t: b.append(t); ob = o
        t, o = one(['-unroll'], c)
        if t: u.append(t); ou = o
    if not b or not u:
        print(f'{c:<8} (missing) base={b} unroll={u}'); continue
    bm, um = min(b), min(u)
    tb += bm; tu += um
    flag = 'OK' if ob == ou else f'MISMATCH {ob} vs {ou}'
    print(f'{c:<8}{bm/1e6:>10.1f}{um/1e6:>11.1f}{bm/um:>7.2f}x   {flag}')
print(f'{"TOTAL":<8}{tb/1e6:>10.1f}{tu/1e6:>11.1f}{tb/tu:>7.2f}x')
