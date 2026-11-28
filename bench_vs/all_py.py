import time

# Python 只有 64 位整数（无溢出回绕），所以各用例的结果与 C/Go/Vylog 不完全可比。
# 这里报的是「同样的算法、同样的轮次」的耗时，用来对比解释器开销。

def b_sum(n):
    s = 0
    for i in range(n):
        s += i * i
    return s


def b_biz(n):
    total = 0
    for i in range(n):
        tmp = i * 37 + 11
        amt = tmp - (tmp // 100) * 100
        if amt < 20:
            total += amt * 3
        if amt < 50:
            total += amt * 2
        if amt < 80:
            total += amt
        if amt > 90:
            total += 5
        total += 7
    return total


M = (1 << 64) - 1


def b_core(n):
    a, b, c, d, e, f = 1, 2, 3, 4, 5, 6
    for _ in range(n):
        a = (a * 1664525 + 1013904223) & M
        b = (b * 1664525 + 1013904223) & M
        c = (c * 1664525 + 1013904223) & M
        d = (d * 1664525 + 1013904223) & M
        e = (e * 1664525 + 1013904223) & M
        f = (f * 1664525 + 1013904223) & M
    return (a + b + c + d + e + f) & M


def b_arr(n):
    a = [1, 2, 3, 4, 5, 6, 7, 8]
    s = 0
    j = 0
    for _ in range(n):
        s += a[j]
        j += 1
        if j == 8:
            j = 0
    return s


CASES = [
    ("sum", b_sum, 3000000, 2),
    ("biz", b_biz, 2000000, 2),
    ("core", b_core, 200000, 5),
    ("arr", b_arr, 1000000, 5),
]

for name, fn, n, rep in CASES:
    fn(n)  # 预热
    best = float("inf")
    r = 0
    for _ in range(3):
        t0 = time.perf_counter_ns()
        for _ in range(rep):
            r = fn(n)
        dt = (time.perf_counter_ns() - t0) / rep
        if dt < best:
            best = dt
    print(f"{name:<6} {best:12.3f} ns  result={r}")
