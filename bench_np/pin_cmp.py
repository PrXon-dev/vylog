"""pin_cmp.py -- 同一颗物理核上比 sumv，把「实现差距」和「环境差距」分开。

之前 battle.py 不绑核、simd_t.py 绑 core 2，两个数字不可比：
Meteor Lake 是 P/E 混合核，调度器把 numba 放到 P 核就是白送的 1.4x。

口径统一：
  - 三种实现都 SetProcessAffinityMask + SetThreadAffinityMask 到同一逻辑核
  - 都是 min-of-7，每轮 100 次求和，报 us/轮
  - 数据同一份：a[i] = (i*7919) % 1000
"""
import ctypes
import os
import subprocess
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

CORE = int(sys.argv[1]) if len(sys.argv) > 1 else 2
N = 50000
IT = 100
REPS = 7

k32 = ctypes.windll.kernel32


def pin(core):
    mask = 1 << core
    k32.SetProcessAffinityMask(k32.GetCurrentProcess(), mask)
    k32.SetThreadAffinityMask(k32.GetCurrentThread(), mask)


def timeit(fn):
    best = float("inf")
    for _ in range(REPS):
        t0 = time.perf_counter()
        for _ in range(IT):
            fn()
        best = min(best, time.perf_counter() - t0)
    return best / IT * 1e6


a = np.arange(N, dtype=np.int64)
a[:] = (a * 7919) % 1000

print("core=%d  n=%d  it=%d  reps=%d" % (CORE, N, IT, REPS))
print("  buffer ptr %% 64 = %d" % (a.ctypes.data % 64))

rows = []

# ---- C replica of k_sum64 (already compiled) ----
exe = os.path.join(HERE, "_sumref.exe")
if os.path.exists(exe):
    out = subprocess.run([exe, str(CORE), str(N), str(IT)],
                         capture_output=True, text=True).stdout
    for line in out.splitlines():
        f = line.split()
        if not f:
            continue
        for tag, name in (("k_sum64x8", "C 8-acc"),
                          ("k_sum64a", "C replica(aligned)"),
                          ("k_sum64 ", "C replica(k_sum64)")):
            if tag in line:
                # "  k_sum64   (4 acc, unaligned) %8.3f us ..."
                i = f.index("us")
                rows.append((name, float(f[i - 1])))
                break

# ---- numpy ----
pin(CORE)
rows.append(("numpy sum", timeit(lambda: int(a.sum()))))

# ---- numba ----
try:
    import numba

    @numba.njit(cache=False)
    def nb_sum(x):
        s = 0
        for i in range(x.shape[0]):
            s += x[i]
        return s

    nb_sum(a)                       # warm: compile for this dtype
    pin(CORE)                       # njit may have moved the thread
    rows.append(("numba njit sum", timeit(lambda: nb_sum(a))))
except ImportError:
    pass

# ---- numexpr ----
try:
    import numexpr as ne
    ne.evaluate("sum(a)", local_dict={"a": a})
    pin(CORE)
    rows.append(("numexpr sum", timeit(lambda: float(ne.evaluate("sum(a)", local_dict={"a": a})))))
except ImportError:
    pass

best = min(r[1] for r in rows)
print()
for name, us in rows:
    print("  %-22s %9.3f us   %.2fx" % (name, us, us / best))
