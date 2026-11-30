"""variance.py -- 同一台机器上重复测量，量化波动幅度。

上一轮发现 sumv 在 N=50000 上有时 3.11us、有时 3.94us，
而 C 复刻版有时 2.62us、有时 3.47us —— 波动比"差距"本身还大。
这个脚本把交替测量做 15 轮，给出 min / median / max，判断
benchmark 数字能不能拿来下结论。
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

N = 50000
IT1 = 501
CORE = int(sys.argv[1]) if len(sys.argv) > 1 else 2
ROUNDS = 15

k32 = ctypes.windll.kernel32


def pin(core):
    mask = 1 << core
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def vy_run(it):
    src = open(os.path.join(HERE, "simd", "sumv.vy"), encoding="utf-8").read()
    src = src.replace("var IT = 100", "var IT = %d" % it)
    tmp = os.path.join(HERE, "_v.vy")
    open(tmp, "w", encoding="utf-8").write(src)
    o = subprocess.run([VY, tmp], capture_output=True, text=True).stdout
    os.remove(tmp)
    m = re.search(r"elapsed \(ns\):\s+(\d+)", o)
    return int(m.group(1)) if m else None


def vy_kernel_us():
    lo = min(vy_run(1) for _ in range(3))
    hi = min(vy_run(IT1) for _ in range(3))
    return (hi - lo) / (IT1 - 1) / 1000.0


def c_kernel_us():
    out = subprocess.run([os.path.join(HERE, "_sumref.exe"), str(CORE), str(N), "200"],
                         capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "k_sum64 " in line:
            f = line.split()
            return float(f[f.index("us") - 1])
    return None


pin(CORE)
vy, cc = [], []
for i in range(ROUNDS):
    v = vy_kernel_us()
    c = c_kernel_us()
    vy.append(v)
    cc.append(c)
    print("  round %2d   vylog %7.3f us   C %7.3f us   ratio %.2fx"
          % (i + 1, v, c, v / c))


def stat(name, xs):
    print("  %-6s min %.3f  median %.3f  max %.3f  spread %.2fx"
          % (name, min(xs), statistics.median(xs), max(xs), max(xs) / min(xs)))


print()
stat("vylog", vy)
stat("C", cc)
rv = [v / c for v, c in zip(vy, cc)]
print("  ratio  min %.2f  median %.2f  max %.2f" % (min(rv), statistics.median(rv), max(rv)))
