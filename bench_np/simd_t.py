"""bench_np：SIMD 版本 vs 标量版本，纯内核计时。

口径：同一份源码生成 IT=1 与 IT=IT1 两个变体，各取 min-of-N 的
`elapsed (ns)`，相减再除以 (IT1-1)——那是程序自报的纯内核时段，不含
进程启动、编译和页错误。两个变体的输出必须逐位一致。

（`-bench=N` 不能用于这里：它只在 JIT 特化路径生效，含 batch 格的程序
整体回退解释器，-bench 于是变成空操作。）
"""
import ctypes
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")
IT1 = 501
N = 5
PIN = 2


def pin():
    k = ctypes.windll.kernel32
    k.SetProcessAffinityMask(k.GetCurrentProcess(), 1 << PIN)
    k.SetThreadAffinityMask(k.GetCurrentThread(), 1 << PIN)


def run(src, it, tag):
    tmp = os.path.join(HERE, "_b%s.vy" % tag)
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
    lo = hi = 1 << 62
    cl = ch = 1 << 62
    out = ""
    for i in range(N):
        n1, c1, o1 = run(src, 1, "lo%d" % i)
        n2, c2, o2 = run(src, IT1, "hi%d" % i)
        assert o1 == o2, (o1, o2)
        lo, hi, cl, ch, out = min(lo, n1), min(hi, n2), min(cl, c1), min(ch, c2), o1
    return (hi - lo) / (IT1 - 1), (ch - cl) / (IT1 - 1), out


if __name__ == "__main__":
    pin()
    for f in sys.argv[1:]:
        ns, cyc, out = bench(f)
        print("%-22s %10.3f us %10.0f cyc  %s" % (os.path.basename(f), ns / 1000, cyc, out))
