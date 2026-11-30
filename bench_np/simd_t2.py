"""simd_t2.py -- 修正口径的内核计时。

旧口径的问题（simd_t.py）：
  纯内核 = (IT=501 进程总耗时) − (IT=1 进程总耗时)
两个数来自**两个不同进程**，各自带一段高度可变的启动成本。
实测 IT=1 的总耗时在 449us ~ 973us 之间摆（2.1x），
IT=501 在 2399us ~ 3749us 之间摆。相减后残差摊到 500 轮上，
给出 ±2us 的抖动——而信号本身只有 3us。**旧数字不能用来排名。**

这里的做法：
  - IT 差值拉大到 4000 轮，让信号（~12ms）远大于噪声（~1ms）
  - 两端各自 min-of-9，把启动成本的抖动压到最小值
  - 同时报 TSC 口径（不变量 TSC，2.69GHz，不受变频影响）
"""
import ctypes
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")

IT_LO = 1001
IT_HI = 5001
REPS = 9
PIN = 2

k32 = ctypes.windll.kernel32


def pin():
    mask = 1 << PIN
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def run(src, it, tag):
    tmp = os.path.join(HERE, "_t2%s.vy" % tag)
    open(tmp, "w", encoding="utf-8").write(src.replace("var IT = 100", "var IT = %d" % it))
    o = subprocess.run([VY, tmp], capture_output=True, text=True).stdout
    os.remove(tmp)

    def g(k):
        m = re.search(k + r":\s+(\d+)", o)
        return int(m.group(1)) if m else None

    m = re.search(r"^\s+output:(.*)$", o, re.M)
    return g(r"elapsed \(ns\)"), g(r"TSC cycles"), (m.group(1).strip() if m else "")


def bench(path):
    src = open(path, encoding="utf-8").read()
    lo = hi = cl = ch = None
    out = ""
    for i in range(REPS):
        n1, c1, o1 = run(src, IT_LO, "lo")
        n2, c2, o2 = run(src, IT_HI, "hi")
        assert o1 == o2, (o1, o2)
        lo = n1 if lo is None else min(lo, n1)
        hi = n2 if hi is None else min(hi, n2)
        cl = c1 if cl is None else min(cl, c1)
        ch = c2 if ch is None else min(ch, c2)
        out = o1
    k = IT_HI - IT_LO
    return (hi - lo) / k, (ch - cl) / k, out


if __name__ == "__main__":
    pin()
    for f in sys.argv[1:]:
        ns, cyc, out = bench(f)
        print("%-24s %8.3f us %10.0f cyc  %s" % (os.path.basename(f), ns / 1000, cyc, out))
