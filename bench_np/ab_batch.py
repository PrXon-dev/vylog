"""ab_batch.py -- 只针对「OP_BATCH 进 JIT」这一改动的 A/B。

同一份程序、同一颗核，交替测：
  默认（JIT 打开）  vs  -nocomp（强制解释器）

两者输出必须逐字一致，否则这个改动就是错的。
报 median / MAD，把「改动效果」和「机器抖动」分开。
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

CORE = int(sys.argv[1]) if len(sys.argv) > 1 else 2
ROUNDS = int(sys.argv[2]) if len(sys.argv) > 2 else 9
ITS = [1000, 2000, 3000, 4000, 5000]

k32 = ctypes.windll.kernel32


def pin():
    mask = 1 << CORE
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


def run(src, it, flags):
    p = os.path.join(HERE, "_ab.vy")
    open(p, "w", encoding="utf-8").write(src.replace("var IT = 100", "var IT = %d" % it))
    o = subprocess.run([VY] + flags + [p], capture_output=True, text=True).stdout
    os.remove(p)
    ns = re.search(r"elapsed \(ns\):\s+(\d+)", o)
    out = re.search(r"^\s+output:(.*)$", o, re.M)
    return (int(ns.group(1)) if ns else None,
            out.group(1).strip() if out else None,
            "specialised" in o)


def bench(src, flags):
    xs, ys = [], []
    out = None
    for it in ITS:
        v, o2, spec = run(src, it, flags)
        if v is None:
            return None, None, False
        xs.append(it)
        ys.append(v)
        out = o2
    return ols(xs, ys)[1] / 1000.0, out, spec


pin()
for name in ("sumv", "elem", "matmul"):
    src = open(os.path.join(HERE, "simd", name + ".vy"), encoding="utf-8").read()
    js, i_s = [], []
    outs = set()
    spec_j = spec_i = False
    for _ in range(ROUNDS):
        j, oj, sj = bench(src, [])
        i, oi, si = bench(src, ["-nocomp"])
        if j is None or i is None:
            print("%s: skipped" % name)
            break
        js.append(j)
        i_s.append(i)
        outs.add(oj)
        outs.add(oi)
        spec_j, spec_i = spec_j or sj, spec_i or si
    if not js:
        continue
    mj, mi = statistics.median(js), statistics.median(i_s)
    print("\n=== %s ===" % name)
    print("  JIT      %8.3f us  (native=%s)  min %.2f max %.2f"
          % (mj, spec_j, min(js), max(js)))
    print("  interp   %8.3f us  (native=%s)  min %.2f max %.2f"
          % (mi, spec_i, min(i_s), max(i_s)))
    print("  speedup  %.2fx   outputs identical: %s"
          % (mi / mj, "YES" if len(outs) == 1 else "NO -> %s" % outs))
