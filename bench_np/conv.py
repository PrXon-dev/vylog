"""conv.py -- 规模扫描：Vylog 与 C 的差距在什么规模上收敛。

诊断逻辑：
  - 小 N（L1/L2 内）差距大、大 N（DRAM）差距小 -> 瓶颈是每轮开销
  - 全 N 段差距恒定                       -> 瓶颈是每元素成本
  - 全 N 段都收敛到 1.0x                  -> 内存带宽主导，实现无差

两边都用回归斜率（对 IT 回归），交替采样，报 median 比值。
"""
import ctypes
import os
import re
import statistics
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")

PIN = int(sys.argv[1]) if len(sys.argv) > 1 else 2
ROUNDS = int(sys.argv[2]) if len(sys.argv) > 2 else 7

k32 = ctypes.windll.kernel32


def pin():
    mask = 1 << PIN
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def ols(xs, ys):
    n = len(xs)
    sx, sy = sum(xs), sum(ys)
    sxx = sum(x * x for x in xs)
    sxy = sum(x * y for x, y in zip(xs, ys))
    den = n * sxx - sx * sx
    b = (n * sxy - sx * sy) / den
    return (sy - b * sx) / n, b


TMPL = open(os.path.join(HERE, "simd", "sumv.vy"), encoding="utf-8").read()


def vy_at(n, it):
    src = TMPL.replace("50000", str(n)).replace("var IT = 100", "var IT = %d" % it)
    p = os.path.join(HERE, "_conv.vy")
    open(p, "w", encoding="utf-8").write(src)
    o = subprocess.run([VY, p], capture_output=True, text=True).stdout
    os.remove(p)
    m = re.search(r"elapsed \(ns\):\s+(\d+)", o)
    return int(m.group(1)) if m else None


def vy_slope(n):
    # keep total work roughly constant: fewer rounds for big arrays
    its = [i for i in (100, 200, 400, 800, 1600) if i * n <= 40_000_000]
    if len(its) < 3:
        its = [20, 40, 80, 160]
    xs, ys = [], []
    for it in its:
        v = vy_at(n, it)
        if v is not None:
            xs.append(it)
            ys.append(v)
    if len(xs) < 3:
        return None
    return ols(xs, ys)[1] / 1000.0


def c_at(n, reps):
    out = subprocess.run([os.path.join(HERE, "_sumref.exe"), str(PIN), str(n), str(reps)],
                         capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "k_sum64 " in line:
            f = line.split()
            return float(f[f.index("us") - 1])
    return None


NS = [2000, 10000, 50000, 200000, 1000000, 4000000]

pin()
print("  N          vylog(us)   C(us)    ratio")
for n in NS:
    vs, cs = [], []
    for _ in range(ROUNDS):
        v = vy_slope(n)
        c = c_at(n, 200)
        if v is None or c is None:
            continue
        vs.append(v)
        cs.append(c)
    if not vs:
        print("  %-9d (skipped)" % n)
        continue
    vm, cm = statistics.median(vs), statistics.median(cs)
    print("  %-9d %9.3f  %8.3f   %.2fx" % (n, vm, cm, vm / cm))
