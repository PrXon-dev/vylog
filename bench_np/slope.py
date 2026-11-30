"""slope.py -- 用线性回归定内核成本，取代两点相减。

旧口径： (总耗时@IT=501) − (总耗时@IT=1)，两点相减，两点各带一段
可变启动成本，噪声比信号大。

这里：对 IT 取 10 个点，最小二乘拟合
      total_ns(IT) = a + b * IT
斜率 b 才是「每轮内核真实成本」，截距 a 是进程固定成本。
两点的噪声被 10 个点摊平，而且 a 和 b 的不确定性可以直接报出来。
"""
import ctypes
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")

PIN = 2
ITS = [1, 50, 200, 500, 1000, 2000, 3000, 4000, 5000, 6000]
ROUNDS = 3

k32 = ctypes.windll.kernel32


def pin():
    mask = 1 << PIN
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def run(src, it):
    tmp = os.path.join(HERE, "_slope.vy")
    open(tmp, "w", encoding="utf-8").write(src.replace("var IT = 100", "var IT = %d" % it))
    o = subprocess.run([VY, tmp], capture_output=True, text=True).stdout
    os.remove(tmp)

    def g(k):
        m = re.search(k + r":\s+(\d+)", o)
        return int(m.group(1)) if m else None

    return g(r"elapsed \(ns\)"), g(r"TSC cycles")


def ols(xs, ys):
    n = len(xs)
    sx = sum(xs)
    sy = sum(ys)
    sxx = sum(x * x for x in xs)
    sxy = sum(x * y for x, y in zip(xs, ys))
    den = n * sxx - sx * sx
    b = (n * sxy - sx * sy) / den
    a = (sy - b * sx) / n
    # residual std error of the slope
    ss = sum((y - (a + b * x)) ** 2 for x, y in zip(xs, ys))
    s2 = ss / (n - 2) if n > 2 else 0.0
    se = (s2 * n / den) ** 0.5 if den else 0.0
    return a, b, se


def bench(path):
    src = open(path, encoding="utf-8").read()
    # min-of-ROUNDS per IT point, so a scheduler hiccup does not lift the fit
    best = {}
    for it in ITS:
        v = None
        for _ in range(ROUNDS):
            ns, cyc = run(src, it)
            if ns is None:
                continue
            v = ns if v is None else min(v, ns)
        best[it] = v
    xs = [it for it in ITS if best[it] is not None]
    ys = [best[it] for it in xs]
    a, b, se = ols(xs, ys)
    return a, b, se, best


if __name__ == "__main__":
    pin()
    for f in sys.argv[1:]:
        a, b, se, best = bench(f)
        name = os.path.basename(f)
        print("%-16s slope %8.3f us/round  (+-%.3f)   intercept %8.1f us"
              % (name, b / 1000, se / 1000, a / 1000))
        print("%-16s %s" % ("", "  ".join("%d:%d" % (it, v // 1000) for it, v in best.items())))
