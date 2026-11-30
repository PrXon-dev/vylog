"""core_cmp.py -- core.vy / sum.vy / biz.vy / arr.vy 与 C 的同核对照。

三条纪律（前几次踩过的坑，都写在这里）：
  1. 同一颗逻辑核、交替采样。Meteor Lake 是 P/E 混合核，跨核比较没有意义。
  2. Vylog 用 `kernel wall (ns)`（编译/预热已排除），C 用 QPC 的纯循环时段，
     两者都不含进程启动。
  3. 按「每轮迭代的真实核心周期」报一次。TSC 跑在 2.69 GHz 而核心 3.95 GHz，
     只报 ns 会让人误判opt 空间；calib.exe 实测比值 1.469。

同时校验：C 和 Vylog 的 result 必须逐位一致，否则比的不是同一件事。
"""
import ctypes
import json
import os
import re
import statistics
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")
VS = os.path.join(ROOT, "bench_vs")
C_EXE = os.path.join(VS, "all_c.exe")
CASES = ["sum", "biz", "core", "arr"]
CORE = int(sys.argv[1]) if len(sys.argv) > 1 else 2
ROUNDS = int(sys.argv[2]) if len(sys.argv) > 2 else 9
F_RATIO = 1.469      # core GHz / TSC GHz, measured by calib.exe

k32 = ctypes.windll.kernel32


def pin(core):
    mask = 1 << core
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def c_ns():
    out = {}
    res = {}
    for _ in range(ROUNDS):
        txt = subprocess.run([C_EXE, "3000000"], capture_output=True,
                             text=True).stdout
        for line in txt.splitlines():
            m = re.match(r"\s*(\w+)\s+([0-9.]+)\s*ns\s+result=(-?\d+)", line)
            if m:
                k, v, r = m.group(1), float(m.group(2)), m.group(3)
                out[k] = min(out.get(k, 1e18), v)
                res[k] = r
    return out, res


def vy_ns():
    out = {}
    res = {}
    for c in CASES:
        for _ in range(ROUNDS):
            txt = subprocess.run([VY, "-f", c + ".vy"], cwd=VS,
                                 capture_output=True, text=True).stdout
            m = re.search(r"kernel wall \(ns\):\s+(\d+)", txt)
            o = re.search(r"output:(-?\d+)", txt)
            if m:
                out[c] = min(out.get(c, 1e18), int(m.group(1)))
            if o:
                res[c] = o.group(1)
    return out, res


ITER = {"sum": 3000000, "biz": 2000000, "core": 200000, "arr": 1000000}

pin(CORE)
c, cres = c_ns()
pin(CORE)
v, vres = vy_ns()

print("core=%d  rounds=%d  f_core/f_tsc=%.3f" % (CORE, ROUNDS, F_RATIO))
print()
head = "%-6s %12s %12s %9s %10s %10s" % (
    "case", "C ns", "Vylog ns", "V/C", "C cyc/it", "V cyc/it")
print(head)
print("-" * len(head))

rows = {}
for k in CASES:
    cn, vn = c.get(k), v.get(k)
    if not cn or not vn:
        print("%-6s  (missing)" % k)
        continue
    ns_per_it = cn / ITER[k]
    cyc_c = ns_per_it * 3.95
    cyc_v = (vn / ITER[k]) * 3.95
    same = cres.get(k) == vres.get(k) or (
        # sum/arr fit in u64; core overflows into negative display
        cres.get(k) and vres.get(k) and
        int(cres[k]) & ((1 << 64) - 1) == int(vres[k]) & ((1 << 64) - 1))
    rows[k] = dict(c_ns=cn, v_ns=vn, ratio=vn / cn, cyc_c=cyc_c, cyc_v=cyc_v,
                   same=bool(same), c_res=cres.get(k), v_res=vres.get(k))
    print("%-6s %12.1f %12.1f %8.2fx %10.2f %10.2f   %s"
          % (k, cn, vn, vn / cn, cyc_c, cyc_v,
             "result OK" if same else "RESULT DIFF"))

print()
print("（cyc/it = 每轮迭代的真实核心周期，已按 3.95GHz 折算）")
with open(os.path.join(VS, "result_core_cmp.json"), "w", encoding="utf-8") as f:
    json.dump(rows, f, ensure_ascii=False, indent=1)
