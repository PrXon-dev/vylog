"""11 个 AVX2 内核的逐位校验：Vylog 结果 vs Python/numpy 参考。

覆盖 n = 0 / 1 / 2 / 3 / 4 / 5 / 8 / 17（AVX2 主循环吃 4 的倍数，
尾部按标量处理；n<4 曾经越界读，n%16 in {1,2,3} 曾经越界写）。
"""
import os
import re
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")

TMP = os.path.join(HERE, "_kcheck.vy")

HEAD = """var N = %d
var M = %d
var a = w[4096]
var b = w[4096]
var c = w[4096]
var i = 0
var j = 0
var s = 0
var t = 0
"""


def gen(n, m, body):
    fill = []
    for k in range(n * m):
        fill.append("a[%d] = %d" % (k, (k * 7919 + 13) % 1000))
        fill.append("b[%d] = %d" % (k, (k * 104729 + 7) % 1000))
        fill.append("c[%d] = %d" % (k, (k * 15486 + 3) % 1000))
    return HEAD % (n, m) + "\n".join(fill) + "\n" + body + "\n"


def read_out(src):
    open(TMP, "w", encoding="utf-8").write(src)
    o = subprocess.run([VY, TMP], capture_output=True, text=True).stdout
    m = re.search(r"^\s+output:(.*)$", o, re.M)
    if not m:
        return None
    # 输出是 64 位无符号，负数按补码打印；这里还原成有符号再比
    out = []
    for x in m.group(1).split():
        v = int(x) & 0xFFFFFFFFFFFFFFFF
        out.append(v - (1 << 64) if v >= (1 << 63) else v)
    return out


def main():
    fails = []
    sizes = [0, 1, 2, 3, 4, 5, 8, 17]
    for n in sizes:
        a = np.array([(k * 7919 + 13) % 1000 for k in range(max(n, 1))][:n],
                     dtype=np.int64)
        b = np.array([(k * 104729 + 7) % 1000 for k in range(max(n, 1))][:n],
                     dtype=np.int64)
        c0 = np.array([(k * 15486 + 3) % 1000 for k in range(max(n, 1))][:n],
                      dtype=np.int64)

        cases = []

        # sumv / minv / maxv -> 单个标量
        cases.append(("sumv", n, 1, "print sumv(a, N)",
                      [int(a.sum()) if n else 0]))
        cases.append(("minv", n, 1, "print minv(a, N)",
                      [int(a.min()) if n else 0]))
        cases.append(("maxv", n, 1, "print maxv(a, N)",
                      [int(a.max()) if n else 0]))

        # dotv
        cases.append(("dotv", n, 1, "print dotv(a, b, N)",
                      [int((a * b).sum())]))

        # addv / mulv / am2v / absv
        cases.append(("addv", n, 1, "addv(c, a, b, N)\nprint c[0], c[%d]"
                      % max(n - 1, 0),
                      [int((a + b)[0]) if n else 0,
                       int((a + b)[n - 1]) if n else 0]))
        cases.append(("mulv", n, 1, "mulv(c, a, b, N)\nprint c[0], c[%d]"
                      % max(n - 1, 0),
                      [int((a * b)[0]) if n else 0,
                       int((a * b)[n - 1]) if n else 0]))
        cases.append(("am2v", n, 1, "am2v(c, a, b, N)\nprint c[0], c[%d]"
                      % max(n - 1, 0),
                      [int((a + b * 2)[0]) if n else 0,
                       int((a + b * 2)[n - 1]) if n else 0]))
        cases.append(("absv", n, 1, "absv(c, a, N)\nprint c[0], c[%d]"
                      % max(n - 1, 0),
                      [int(abs(a)[0]) if n else 0,
                       int(abs(a)[n - 1]) if n else 0]))

        # axpyv: c += a*k
        for k in (0, 3, -5):
            cases.append(("axpyv%d" % k, n, 1,
                          "axpyv(c, a, %d, N)\nprint c[0], c[%d]"
                          % (k, max(n - 1, 0)),
                          [int((c0 + a * k)[0]) if n else 0,
                           int((c0 + a * k)[n - 1]) if n else 0]))

        # maddv: c += a*b
        cases.append(("maddv", n, 1, "maddv(c, a, b, N)\nprint c[0], c[%d]"
                      % max(n - 1, 0),
                      [int((c0 + a * b)[0]) if n else 0,
                       int((c0 + a * b)[n - 1]) if n else 0]))

        for name, nn, mm, body, want in cases:
            src = gen(nn, mm, body)
            got = read_out(src)
            if got != want:
                fails.append("%s n=%d: got %s want %s" % (name, n, got, want))

    # matmul：n x n
    for n in (1, 2, 3, 4, 5, 8, 17):
        A = np.array([[((i * 7 + j * 13) % 100) for j in range(n)] for i in range(n)],
                     dtype=np.int64)
        B = np.array([[((i * 11 + j * 17) % 100) for j in range(n)] for i in range(n)],
                     dtype=np.int64)
        want = A @ B
        body = "matmul(c, a, b, N)\nprint c[0], c[%d], c[%d], c[%d]" % (
            n - 1, n * (n - 1), n * n - 1)
        src = HEAD % (n, n)
        lines = []
        for i in range(n):
            for j in range(n):
                lines.append("a[%d] = %d" % (i * n + j, A[i][j]))
                lines.append("b[%d] = %d" % (i * n + j, B[i][j]))
                lines.append("c[%d] = 0" % (i * n + j))
        src += "\n".join(lines) + "\n" + body + "\n"
        got = read_out(src)
        exp = [int(want[0][0]), int(want[0][n - 1]),
               int(want[n - 1][0]), int(want[n - 1][n - 1])]
        if got != exp:
            fails.append("matmul n=%d: got %s want %s" % (n, got, exp))

    if os.path.exists(TMP):
        os.remove(TMP)

    if fails:
        print("FAILED %d" % len(fails))
        for f in fails:
            print("  " + f)
        sys.exit(1)
    print("all 11 kernels OK (n = 0,1,2,3,4,5,8,17)")


if __name__ == "__main__":
    main()
