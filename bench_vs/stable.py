#!/usr/bin/env python3
"""按「内核时间」口径测量，不用 elapsed。

两个窗口必须分清（之前踩过）：
  elapsed (ns)      —— 从清零到结束的墙钟，含 JIT 预热
  kernel wall (ns)  —— 只有那次 JIT 内核运行
  steps             —— 全过程步数，含被内核跑掉的那段

所以：比较不同变体时只能用同一个窗口。这里统一用 kernel wall，
并用 kernel 自己的步数（steps 减去预热段）当分母。

用 min-of-N：这台机器有 msedge / cloudmusic 在抢 CPU，单次数据不可信。
"""
import subprocess, re, sys

EXE = "src/vylog.exe"
CASES = ["sum", "biz", "arr", "core"]


def grab(case, extra):
    o = subprocess.run([EXE] + extra + [f"bench_vs/{case}.vy"],
                       capture_output=True, text=True).stdout
    d = {}
    for k, pat in [("wall", r"kernel wall \(ns\): (\d+)"),
                   ("kcyc", r"kernel cycles: (\d+)"),
                   ("runs", r"kernel runs: (\d+)"),
                   ("elapsed", r"elapsed \(ns\): (\d+)"),
                   ("steps", r"^  steps: (\d+)")]:
        m = re.search(pat, o, re.M)
        if m:
            d[k] = int(m.group(1))
    return d


def best(case, extra, n=11):
    got = []
    for _ in range(n):
        d = grab(case, extra)
        if "wall" in d and d["wall"] > 0:
            got.append(d)
    if not got:
        return None
    got.sort(key=lambda x: x["wall"])
    return got[0]


def main():
    n = 11
    if "-n" in sys.argv:
        n = int(sys.argv[sys.argv.index("-n") + 1])

    variants = [("base", []), ("nocount", ["-nocount"])]

    print(f"{'case':<7}{'variant':<10}{'wall_ns':>12}{'elapsed':>12}{'steps':>11}{'runs':>6}")
    print("-" * 60)
    for case in CASES:
        for name, extra in variants:
            d = best(case, extra, n)
            if not d:
                print(f"{case:<7}{name:<10}   (no data)")
                continue
            print(f"{case:<7}{name:<10}{d['wall']:>12}{d.get('elapsed',0):>12}"
                  f"{d.get('steps',0):>11}{d.get('runs',0):>6}")
        print()


if __name__ == "__main__":
    main()
