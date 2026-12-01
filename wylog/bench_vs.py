import io, subprocess, time, os

N = 3000000
PROG = "n = {N}\ns = 0\ni = 0\nwhile i < n\n  s = s + i\n  i = i + 1\nprint s\n"

def t(cmd, reps=3):
    best = None
    for _ in range(reps):
        t0 = time.perf_counter()
        subprocess.run(cmd, capture_output=True, timeout=600)
        dt = time.perf_counter() - t0
        best = dt if best is None else min(best, dt)
    return best

io.open("t1.py","w",encoding="utf-8",newline="\n").write(PROG.format(N=N))
out = subprocess.run(["../src/vylog.exe","wylog.vy"], capture_output=True, text=True, timeout=600).stdout
kern = boot = steps = 0
for line in out.split("\n"):
    s = line.strip()
    if s.startswith("elapsed (ns):"): kern = int(s.split(":")[1])
    if s.startswith("boot to kernel (ns):"): boot = int(s.split(":")[1])
    if s.startswith("steps:"): steps = int(s.split(":")[1])

wall_vy = t(["../src/vylog.exe","wylog.vy"])

src = PROG.format(N=N).replace("print s","print(s)")
src = "\n".join(l+":" if l.strip().startswith("while ") else l for l in src.split("\n"))
io.open("_b.py","w",encoding="utf-8",newline="\n").write(src)
wall_py = t(["python","_b.py"])

# python kernel-only (in-process)
pysrc = f"""import time
n={N}
t0=time.perf_counter()
s=0;i=0
while i<n:
    s=s+i
    i=i+1
print('kernel_ms', (time.perf_counter()-t0)*1000)
"""
io.open("_pk.py","w",encoding="utf-8",newline="\n").write(pysrc)
r = subprocess.run(["python","_pk.py"], capture_output=True, text=True)
pykern = float(r.stdout.split("kernel_ms")[1]) / 1000

print(f"sum 0..N-1 with N={N:,}   ({steps:,} vylog cells)")
print()
print(f"{'':22s}{'kernel (ms)':>14s}{'total wall (ms)':>18s}")
print(f"{'vylog (wylog)':22s}{kern/1e6:14.3f}{wall_vy*1000:18.2f}")
print(f"{'CPython 3':22s}{pykern*1000:14.3f}{wall_py*1000:18.2f}")
print()
print(f"C -O2 (in-process kernel, measured separately): 0.839 ms")
print()
print(f"vylog kernel vs CPython kernel : {pykern/ (kern/1e9):.1f}x faster")
print(f"vylog cells/s                  : {steps/(kern/1e9):,.0f}")
