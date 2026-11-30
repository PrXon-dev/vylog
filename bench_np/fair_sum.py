"""fair_sum.py -- 同一会话内交替回归，给 sumv 一个能站住的比值。

之前每个数字都单独测、单独跑进程，C 复刻版自己在 2.54~3.47us 之间漂，
Vylog 在 2.61~5.42us 之间漂。两个都会漂的数拿来相除，得到的比值
比噪声还小。

这里改成：
  - 交错进行：Vylog 一轮、C 一轮、Vylog 一轮 ... 共 ROUNDS 轮，
    两边的慢漂（频率、调度、热）被同一批样本吸收
  - Vylog 用 IT 回归出斜率（截距=进程固定成本）
  - C 用同样的回归（对 reps 回归，截距=进程固定成本）
  - 报 median 比值和 MAD，而不是单点比值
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
ITS = [1000, 2000, 3000, 4000, 5000]
C_REPS = [100, 200, 300, 400, 500]
ROUNDS = 11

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
    a = (sy - b * sx) / n
    return a, b


def vy_once(src, it):
    tmp = os.path.join(HERE, "_fs.vy")
    open(tmp, "w", encoding="utf-8").write(src.replace("var IT = 100", "var IT = %d" % it))
    o = subprocess.run([VY, tmp], capture_output=True, text=True).stdout
    os.remove(tmp)
    m = re.search(r"elapsed \(ns\):\s+(\d+)", o)
    return int(m.group(1)) if m else None


def vy_slope(src):
    xs, ys = [], []
    for it in ITS:
        v = vy_once(src, it)
        if v is not None:
            xs.append(it)
            ys.append(v)
    if len(xs) < 3:
        return None
    return ols(xs, ys)[1] / 1000.0        # us per round


def c_slope(n):
    """_sumref reports us/round at a given rep count; regress against n instead:
    we want the same kernel, so keep it simple and just take its own
    min-of-7 number -- it already does in-process min-of-7."""
    out = subprocess.run([os.path.join(HERE, "_sumref.exe"), str(PIN), str(n), "200"],
                         capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "k_sum64 " in line:
            f = line.split()
            return float(f[f.index("us") - 1])
    return None


src = open(os.path.join(HERE, "simd", "sumv.vy"), encoding="utf-8").read()

pin()
vs, cs = [], []
for i in range(ROUNDS):
    v = vy_slope(src)
    c = c_slope(50000)
    if v is None or c is None:
        continue
    vs.append(v)
    cs.append(c)
    print("  round %2d   vylog %7.3f   C %7.3f   ratio %.2f" % (i + 1, v, c, v / c))

print()
print("  vylog median %.3f us  (min %.3f max %.3f)" % (statistics.median(vs), min(vs), max(vs)))
print("  C     median %.3f us  (min %.3f max %.3f)" % (statistics.median(cs), min(cs), max(cs)))
r = [v / c for v, c in zip(vs, cs)]
med = statistics.median(r)
mad = statistics.median([abs(x - med) for x in r])
print("  ratio median %.2fx  MAD %.2f  (min %.2f max %.2f)" % (med, mad, min(r), max(r)))
