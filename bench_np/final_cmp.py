"""final_cmp.py -- 同核交替 + 回归斜率，给 Vylog / numpy / numexpr / numba
一个能站住的四列表。

为什么不用 battle.py 的数字：
  - 那边不绑核，Meteor Lake 的 P/E 混合核会让结果随机偏向某一方
  - 两边各自 min-of-7，但处于不同时间窗口，频率/热状态不同

这里的做法：
  - 全程 SetProcessAffinityMask 到同一颗逻辑核
  - 每个实现都测 min-of-reps，交替进行（Vylog -> numpy -> numexpr -> numba）
  - Vylog 用对 IT 的线性回归斜率（截距=进程固定成本），消除启动噪声
  - 报 median / MAD，不报单点

用法: python bench_np/final_cmp.py [core]
"""
import ctypes
import os
import re
import statistics
import subprocess
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")

CORE = int(sys.argv[1]) if len(sys.argv) > 1 else 2
ROUNDS = int(sys.argv[2]) if len(sys.argv) > 2 else 5
N = 50000
M = 64
ITS = [1000, 2000, 3000, 4000, 5000]
CREPS = 100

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
    return (sy - (n * sxy - sx * sy) / den * sx) / n, (n * sxy - sx * sy) / den


def vy_slope(vy):
    src = open(vy, encoding="utf-8").read()
    xs, ys = [], []
    for it in ITS:
        p = os.path.join(HERE, "_fc.vy")
        open(p, "w", encoding="utf-8").write(src.replace("var IT = 100", "var IT = %d" % it))
        o = subprocess.run([VY, p], capture_output=True, text=True).stdout
        os.remove(p)
        m = re.search(r"elapsed \(ns\):\s+(\d+)", o)
        if m:
            xs.append(it)
            ys.append(int(m.group(1)))
    if len(xs) < 3:
        return None
    return ols(xs, ys)[1] / 1000.0


def timeit(fn, it=CREPS, reps=7):
    best = float("inf")
    for _ in range(reps):
        t0 = time.perf_counter()
        for _ in range(it):
            fn()
        best = min(best, time.perf_counter() - t0)
    return best / it * 1e6


# ---------- data ----------
a = np.arange(N, dtype=np.int64)
a[:] = (a * 7919) % 1000
b = np.arange(N, dtype=np.int64)
b[:] = (b * 104729) % 1000
c = np.zeros(N, dtype=np.int64)

ma = np.arange(M * M, dtype=np.int64).reshape(M, M)
ma[:] = (ma * 7 + (np.arange(M)[:, None] * 13)) % 100
mb = np.arange(M * M, dtype=np.int64).reshape(M, M)
mb[:] = (mb * 11 + (np.arange(M)[:, None] * 17)) % 100
mc = np.zeros((M, M), dtype=np.int64)

import numexpr as ne
import numba


@numba.njit(cache=False)
def nb_sum(x):
    s = 0
    for i in range(x.shape[0]):
        s += x[i]
    return s


@numba.njit(cache=False)
def nb_am2(dst, x, y):
    n = x.shape[0]
    for i in range(n):
        dst[i] = x[i] + y[i] * 2


@numba.njit(cache=False)
def nb_mm(dst, x, y):
    n = x.shape[0]
    for i in range(n):
        for k in range(n):
            aik = x[i, k]
            for j in range(n):
                dst[i, j] += aik * y[k, j]


SHAPES = [
    ("sumv", os.path.join(HERE, "simd", "sumv.vy")),
    ("elem", os.path.join(HERE, "simd", "elem.vy")),
    ("matmul", os.path.join(HERE, "simd", "matmul.vy")),
]

REF = {
    "sumv": [("numpy", lambda: int(a.sum())),
             ("numexpr", lambda: float(ne.evaluate("sum(a)", local_dict={"a": a}))),
             ("numba", lambda: nb_sum(a))],
    "elem": [("numpy", lambda: np.add(a, b * 2, out=c)),
             ("numexpr", lambda: ne.evaluate("a + b*2", out=c, local_dict={"a": a, "b": b})),
             ("numba", lambda: nb_am2(c, a, b))],
    "matmul": [("numpy", lambda: np.matmul(ma, mb, out=mc)),
               ("numba", lambda: nb_mm(mc, ma, mb))],
}

pin()
# warm every njit once outside the timed region
nb_sum(a), nb_am2(c, a, b), nb_mm(mc, ma, mb)

for name, vy in SHAPES:
    vs = []
    refs = {n: [] for n, _ in REF[name]}
    for _ in range(ROUNDS):
        vs.append(vy_slope(vy))
        pin()
        for n, fn in REF[name]:
            refs[n].append(timeit(fn))
    row = [("vylog", statistics.median(vs))]
    for n, _ in REF[name]:
        row.append((n, statistics.median(refs[n])))
    best = min(v for _, v in row)
    print("\n=== %s ===" % name)
    for n, v in row:
        print("  %-8s %9.3f us   %.2fx" % (n, v, v / best))
