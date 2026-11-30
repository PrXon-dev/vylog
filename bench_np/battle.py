"""battle.py -- numpy / numexpr / numba on the same three shapes Vylog runs.

The point is not "who wins" in the abstract: each library is measured on
the shape it is best at, with the same data, the same iteration count and
a min-of-N so a stray GC or a scheduler tick does not decide the winner.

Shapes (mirroring bench_np/*.vy):
  sumv    sum(a)                      reduction, no dependency
  elem    c = a + b * 2               elementwise, no dependency
  matmul  64x64 int64                 blocking, reuses each row

Run:  python bench_np/battle.py
"""
import sys
import time

import numpy as np
import numexpr as ne

try:
    import numba
except ImportError:  # pragma: no cover
    numba = None

N = 50000
IT = 100
M = 64

rng = np.random.default_rng(12345)
A = rng.integers(0, 1000, N, dtype=np.int64)
B = rng.integers(0, 1000, N, dtype=np.int64)
C = np.zeros(N, dtype=np.int64)

MA = rng.integers(-100, 100, (M, M), dtype=np.int64)
MB = rng.integers(-100, 100, (M, M), dtype=np.int64)
MC = np.zeros((M, M), dtype=np.int64)


def timeit(fn, it=IT, reps=7):
    """min-of-reps of the whole `it` rounds, in microseconds per round."""
    best = float("inf")
    for _ in range(reps):
        t0 = time.perf_counter()
        for _ in range(it):
            fn()
        el = time.perf_counter() - t0
        best = min(best, el)
    return best / it * 1e6


def banner(name):
    print("\n=== %s ===" % name)


# ---------------------------------------------------------------- sumv
def np_sumv():
    return int(A.sum())


def ne_sumv():
    return int(ne.evaluate("sum(A)"))


if numba is not None:
    @numba.njit(cache=False)
    def nb_sumv(a):
        s = 0
        for i in range(a.shape[0]):
            s += a[i]
        return s


# ---------------------------------------------------------------- elem
def np_elem():
    np.add(A, B * 2, out=C)


def ne_elem():
    ne.evaluate("A + B * 2", out=C)


if numba is not None:
    @numba.njit(cache=False)
    def nb_elem(a, b, c):
        n = a.shape[0]
        for i in range(n):
            c[i] = a[i] + b[i] * 2


# ---------------------------------------------------------------- matmul
def np_matmul():
    np.matmul(MA, MB, out=MC)


if numba is not None:
    @numba.njit(cache=False)
    def nb_matmul(a, b, c):
        n = a.shape[0]
        for i in range(n):
            for k in range(n):
                aik = a[i, k]
                for j in range(n):
                    c[i, j] += aik * b[k, j]


def run(name, functions):
    banner(name)
    rows = []
    for label, fn in functions:
        try:
            fn()                      # warm (JIT compile, first-touch pages)
        except Exception as exc:
            print("  %-10s FAILED: %s" % (label, exc))
            continue
        us = timeit(fn)
        rows.append((label, us))
    if not rows:
        return
    base = max(r[1] for r in rows)
    for label, us in rows:
        print("  %-10s %10.3f us   %.2fx slower than best" % (label, us, us / min(r[1] for r in rows)))
    return dict(rows)


res = {}
res["sumv"] = run("sumv   sum(a)  n=50000", [
    ("numpy", np_sumv),
    ("numexpr", ne_sumv),
    ("numba", (lambda: nb_sumv(A)) if numba else None),
][: 3 if numba else 2])

res["elem"] = run("elem   c = a + b*2  n=50000", [
    ("numpy", np_elem),
    ("numexpr", ne_elem),
    ("numba", (lambda: nb_elem(A, B, C)) if numba else None),
][: 3 if numba else 2])

res["matmul"] = run("matmul 64x64 int64", [
    ("numpy", np_matmul),
    ("numba", (lambda: nb_matmul(MA, MB, MC)) if numba else None),
][: 2 if numba else 1])

# numexpr has no integer matrix product: it would silently promote to
# float, which is a different computation, so it is left out of matmul.
print("\n(numexpr 不参与 matmul：它没有整数矩阵乘，会静默提升成 float)")

print("\n--- summary (us per round, lower is better) ---")
for k, v in res.items():
    if not v:
        continue
    best = min(v.values())
    print("%-8s " % k + "  ".join("%s=%.3f" % (n, u) for n, u in v.items()) +
          "   best=%s" % min(v, key=v.get))
