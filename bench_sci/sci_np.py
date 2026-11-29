"""科学计算内核对照：NumPy。

诚实声明：numpy 的对应实现是 *浮点 + SIMD*（AVX / OpenBLAS），
Vylog 是 *整数标量*。差距里既有向量宽度，也有 BLAS 多线程，
不是同一个算法。这里同时给 int64（与 Vylog 同算法）和 float64 两档。

计时口径：Python 每次调用有约 1µs 的分派开销，和 N=4000 的内核本身同量级，
直接测 per-call 会把内核淹掉。所以用「同一函数在 N 与 N=8 上的耗时之差」
做去卷积，N=8 时剩下的就是纯分派开销。
"""
import time, numpy as np

REP = 200          # 每个测量点内部重复次数
TRIALS = 9         # 取 min-of-N

def t_call(fn):
    """一次调用（含 Python 分派）的耗时，ns。"""
    best = 1e30
    for _ in range(TRIALS):
        t0 = time.perf_counter()
        for _ in range(REP):
            fn()
        t1 = time.perf_counter()
        best = min(best, (t1 - t0) * 1e9 / REP)
    return best

def kernel_ns(fn, tiny):
    """去卷积：大 N 的耗时减去 N=8 的分派开销。"""
    return t_call(fn) - t_call(tiny), t_call(tiny)

def build(N, dtype):
    i = np.arange(N, dtype=dtype)
    return (i * dtype(37) + dtype(11)) % dtype(1000), (i * dtype(91) + dtype(7)) % dtype(1000)

def run(dtype, tag):
    res = {}

    # ---- dot ----
    N = 4000
    A, B = build(int(N), dtype); a8, b8 = A[:8], B[:8]
    k, ov = kernel_ns(lambda: np.dot(A, B), lambda: np.dot(a8, b8))
    res['dot'] = (k, ov, int(np.dot(A, B)))

    # ---- reduce ----
    N = 8000
    A, _ = build(int(N), dtype); a8 = A[:8]
    k, ov = kernel_ns(lambda: A.sum(), lambda: a8.sum())
    res['reduce'] = (k, ov, int(A.sum()))

    # ---- prefix ----
    N = 4000
    A, _ = build(int(N), dtype); a8 = A[:8]
    k, ov = kernel_ns(lambda: np.cumsum(A), lambda: np.cumsum(a8))
    res['prefix'] = (k, ov, int(np.cumsum(A)[-1]))

    # ---- saxpy ----
    N = 2500
    X, Y = build(int(N), dtype); x8, y8 = X[:8], Y[:8]
    K = dtype(7)
    k, ov = kernel_ns(lambda: K * X + Y, lambda: K * x8 + y8)
    res['saxpy'] = (k, ov, int((K*X + Y).sum()))

    # ---- conv 5-tap ----
    N = 4000
    A, _ = build(int(N), dtype); a8 = A[:8]
    f   = lambda arr: (arr[:-4] + dtype(2)*arr[1:-3] + dtype(3)*arr[2:-2]
                       + dtype(2)*arr[3:-1] + arr[4:])
    k, ov = kernel_ns(lambda: f(A), lambda: f(a8))
    res['conv'] = (k, ov, int(f(A).sum()))

    print(f"=== {tag} ===")
    print(f"  {'kernel':8s} {'净内核(ns)':>12s} {'分派开销(ns)':>13s}  result")
    for kk in ['dot','reduce','prefix','saxpy','conv']:
        k, ov, val = res[kk]
        print(f"  {kk:8s} {k:12.0f} {ov:13.0f}  {val}")
    return res

if __name__ == '__main__':
    run(np.int64,   "int64   整数（与 Vylog 同算法，numpy 内部标量循环）")
    run(np.float64, "float64 浮点（AVX/OpenBLAS 口径，仅供参考）")
