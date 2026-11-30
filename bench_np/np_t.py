"""numpy 侧同口径计时：内核段 min-of-7，perf_counter。

与 simd_t.py 对齐的是「100 次内核的总时间」，不是单次调用。
"""
import ctypes
import sys
import time

import numpy as np

PIN = 2
IT = 100


def pin():
    k = ctypes.windll.kernel32
    k.SetProcessAffinityMask(k.GetCurrentProcess(), 1 << PIN)
    k.SetThreadAffinityMask(k.GetCurrentThread(), 1 << PIN)


def best(fn, n=7):
    b = 1e18
    for _ in range(n):
        t0 = time.perf_counter()
        for _ in range(IT):
            r = fn()
        dt = (time.perf_counter() - t0) * 1000
        b = min(b, dt)
    return b, r


if __name__ == "__main__":
    pin()
    which = sys.argv[1] if len(sys.argv) > 1 else "all"
    if which in ("all", "sum"):
        i = np.arange(50000, dtype=np.int64)
        a = (i * 7919) % 1000
        ms, s = best(lambda: np.add.reduce(a))
        print("sumv    %9.3f ms  %d" % (ms, s))
    if which in ("all", "elem"):
        i = np.arange(50000, dtype=np.int64)
        a = (i * 7919) % 1000
        b = (i * 104729) % 1000
        c = np.empty(50000, dtype=np.int64)
        f = lambda: np.add(a, np.multiply(b, 2), out=c)
        ms, _ = best(f)
        print("elem    %9.3f ms  %d %d" % (ms, c[0], c[-1]))
    if which in ("all", "matmul"):
        d = 64
        r = np.arange(d * d, dtype=np.int64)
        A = ((r // d) * 7 + (r % d) * 13) % 100
        B = ((r // d) * 11 + (r % d) * 17) % 100
        A = A.reshape(d, d)
        B = B.reshape(d, d)
        f = lambda: A @ B
        ms, C = best(f)
        print("matmul  %9.3f ms  %d %d" % (ms, C[0][0], C[d - 1][d - 1]))
