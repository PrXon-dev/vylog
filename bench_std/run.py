#!/usr/bin/env python3
"""benchmarksgame 标准用例 nsieve 同台对比

五份 C/Go 对照，每一份代表一条不同的「公平口径假设」：

  C (u8,    malloc+memset)   官方原版；每元素 1 字节，每次重新分配
  C (u64,   malloc+memset)   数据宽度对齐 Vylog（每元素 8 字节）
  C (u64,   calloc)          零初始化对齐 Go 的 make([]bool,n)
  C (u64,   reuse)           数组复用、零缺页 —— 唯一真正对齐 Vylog scratch 语义
  Go  ([]bool)               官方 Go

为什么必须给四个 C
- 每元素宽度差 8 倍（u8 vs u64）
- 分配策略差一个数量级：新 mmap 的页第一次写会触发缺页异常，
  实测 malloc+memset 1.35ms → reuse 1.16ms → calloc 2.06ms
不把这些分开，得到的倍数没法定性。

计时口径
- 全部用「进程内 QPC/秒表」，只量算法本身，排除进程启动。
  Vylog 报 kernel wall (ns)（JIT 的纯内核时段）与 AOT 的同名字段。
  C/Go 用 QueryPerformanceCounter / time.Since 包住主循环。
- min-of-9，进程钉 CPU 2。
"""
import os, re, subprocess, ctypes, json, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")
PIN_CPU = 2
N = 9


def pin_process():
    k = ctypes.windll.kernel32
    k.SetProcessAffinityMask(k.GetCurrentProcess(), 1 << PIN_CPU)


def run_inner(cmd, pat, n=N):
    """跑 n 次，返回 (min_inner_ns, outputs, wall_min_ns)"""
    import time
    inner, walls, outs = [], [], None
    for _ in range(n):
        t0 = time.perf_counter_ns()
        p = subprocess.run(cmd, capture_output=True, text=True, cwd=HERE, timeout=600)
        t1 = time.perf_counter_ns()
        walls.append(t1 - t0)
        m = re.search(pat, p.stdout)
        if m:
            v = m.group(1) or m.group(2)
            # Go 的 time.Since 偶发返回 0（单调时钟读数不够精细），
            # 计入 min 会把整项压成 0.000。0 不是有效测量，丢掉。
            if int(v) > 0:
                inner.append(int(v))
        if outs is None:
            outs = " ".join(re.findall(r"14683|7837|4203", p.stdout))
    return (min(inner) if inner else None), outs, min(walls)


def main():
    pin_process()

    aot = os.path.join(HERE, "nsieve_aot.exe")
    aotb = os.path.join(HERE, "nsieve_bit_aot.exe")
    print("building Vylog AOT ...", flush=True)
    subprocess.run([VY, f"-aot={aot}", "nsieve.vy"], capture_output=True, text=True, cwd=HERE)
    subprocess.run([VY, f"-aot={aotb}", "nsieve_bit.vy"], capture_output=True, text=True, cwd=HERE)

    cases = [
        ("C u8  malloc",  [os.path.join(HERE, "nsieve_timed_u8.exe"), "4"]),
        ("C u64 malloc",  [os.path.join(HERE, "nsieve_timed_u64.exe"), "4"]),
        ("C u64 calloc",  [os.path.join(HERE, "nsieve_zero.exe"), "4"]),
        ("C u64 reuse",   [os.path.join(HERE, "nsieve_reuse.exe"), "4"]),
        ("Go []bool",     [os.path.join(HERE, "nsieve_timed_go.exe")]),
        ("Vylog-JIT-u8",  [VY, "nsieve.vy"]),
        ("Vylog-AOT-u8",  [aot]),
        ("Vylog-JIT-bit", [VY, "nsieve_bit.vy"]),
        ("Vylog-AOT-bit", [aotb]),
    ]
    PAT = r"elapsed \(ns\): (\d+)|kernel wall \(ns\): (\d+)"

    res = {}
    for name, cmd in cases:
        print(f"== {name} ==", flush=True)
        inner, outs, wall = run_inner(cmd, PAT)
        # 两种模式各自抓一个数
        res[name] = {"inner": inner, "wall": wall, "out": outs}
        print(f"   inner {inner/1e6:.3f} ms   wall {wall/1e6:.3f} ms   [{outs}]", flush=True)

    print("\n### 输出校验（官方 4_out: 14683 7837 4203）")
    allok = True
    for name, _ in cases:
        ok = res[name]["out"] == "14683 7837 4203"
        allok &= ok
        print(f"  {name:<14} {'PASS' if ok else 'FAIL'}  {res[name]['out']}")
    print(f"  => {'全部一致' if allok else '有不一致'}")

    # 以「最严格对齐 Vylog 语义」的 C 为基线
    base_name = "C u64 reuse"
    base = res[base_name]["inner"]

    print(f"\n### 纯算法耗时（ms, min-of-9, 钉 CPU2）")
    print(f"{'impl':<14}{'inner ms':>11}{'vs ' + base_name:>22}")
    print("-" * 47)
    ranked = sorted(cases, key=lambda c: res[c[0]]["inner"] or 1e18)
    for name, _ in ranked:
        v = res[name]["inner"]
        print(f"{name:<14}{v/1e6:>11.3f}{v/base:>21.2f}x")

    print(f"\n### 含进程启动的墙钟（ms）—— 只做参考，真实 CLI 开销")
    print(f"{'impl':<14}{'wall ms':>11}")
    print("-" * 25)
    for name, _ in cases:
        print(f"{name:<14}{res[name]['wall']/1e6:>11.3f}")

    with open(os.path.join(HERE, "result_std.json"), "w", encoding="utf-8") as f:
        json.dump(res, f, ensure_ascii=False, indent=1)
    print("\nsaved -> result_std.json")


if __name__ == "__main__":
    main()
