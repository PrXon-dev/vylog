#!/usr/bin/env python3
"""七语言跑分：C / Rust / Go / LuaJIT / Node(V8) / CPython / Vylog(JIT+AOT)

口径
- 每用例取 min-of-N（min 最不受系统抢占污染）。
- 全部进程固定在 CPU 2（一个 P 核），与 .aot/final.py 一致。
- Vylog JIT 优先取 `kernel wall (ns)`（只算内核执行，排除编译/预热）；
  该行不存在时（例如整表退回解释器）退回 `elapsed (ns)`，并在表下方
  列出每个用例实际取的是哪一个。绝不静默混用两个口径。
  Vylog AOT 报 `elapsed`：产物进程内计时段。
- 其它语言报各自 im 内部计时（纯循环，已含 JIT 预热轮）。
"""
import os, re, subprocess, sys, ctypes, statistics

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VY = os.path.join(ROOT, "src", "vylog.exe")
LUAJIT = r"D:\Tools\luajit\bin\luajit.exe"
PIN_CPU = 2

CASES = ["sum", "biz", "core", "arr"]

def pin_process():
    k = ctypes.windll.kernel32
    k.SetProcessAffinityMask(k.GetCurrentProcess(), 1 << PIN_CPU)

def run(cmd, n=9, pattern=None, cwd=None):
    vals = []
    for _ in range(n):
        try:
            out = subprocess.run(cmd, capture_output=True, text=True,
                                 cwd=cwd or HERE, timeout=600).stdout
        except Exception:
            continue
        if pattern is None:
            vals.append(out)
        else:
            m = re.search(pattern, out)
            if m:
                try:
                    vals.append(float(m.group(1)))
                except ValueError:
                    pass
    if not vals:
        return None
    if pattern is None:
        return vals
    return min(vals)

def parse_bench_lines(text):
    """把 `sum  1234.5 ns  result=X` 解析成 {name: ns}"""
    d = {}
    for line in text.splitlines():
        m = re.match(r"\s*(sum|biz|core|arr)\s+([0-9.]+)\s*ns", line)
        if m:
            d[m.group(1)] = float(m.group(2))
    return d

def one_shot(cmd, n=9):
    """多次运行取各用例最小值"""
    best = {}
    for _ in range(n):
        try:
            out = subprocess.run(cmd, capture_output=True, text=True,
                                 cwd=HERE, timeout=600).stdout
        except Exception:
            continue
        for k, v in parse_bench_lines(out).items():
            if k not in best or v < best[k]:
                best[k] = v
    return best

MODE = {}

def vylog_jit():
    """优先 kernel wall；没有就退回 elapsed，并记录用的是哪一个。"""
    best = {}
    for c in CASES:
        k = run([VY, "-f", f"{c}.vy"], n=9, pattern=r"kernel wall \(ns\): (\d+)")
        if k:
            best[c], MODE[c] = k, "kernel"
            continue
        e = run([VY, "-f", f"{c}.vy"], n=9, pattern=r"elapsed \(ns\): (\d+)")
        if e:
            best[c], MODE[c] = e, "elapsed"
    return best

def vylog_aot():
    best = {}
    for c in CASES:
        exe = os.path.join(ROOT, ".aot", f"aot_{c}.exe")
        r = subprocess.run([VY, f"-aot={exe}", f"{c}.vy"],
                           capture_output=True, text=True, cwd=HERE)
        if not os.path.exists(exe):
            print(f"  [warn] AOT build failed for {c}: {r.stdout[-200:]}")
            continue
        v = run([exe], n=9, pattern=r"(?:kernel wall|elapsed) \(ns\): (\d+)")
        if v:
            best[c] = v
    return best

def main():
    pin_process()
    res = {}

    print("== C (gcc -O2) ==", flush=True)
    res["C"] = one_shot([os.path.join(HERE, "all_c.exe"), "3000000"])
    print("== Rust (rustc -O) ==", flush=True)
    res["Rust"] = one_shot([os.path.join(HERE, "all_rs.exe")])
    print("== Go ==", flush=True)
    res["Go"] = one_shot([os.path.join(HERE, "all_go.exe")])
    print("== LuaJIT ==", flush=True)
    res["LuaJIT"] = one_shot([LUAJIT, os.path.join(HERE, "all_lua.lua")])
    print("== Node (V8) ==", flush=True)
    res["Node"] = one_shot(["node", os.path.join(HERE, "all_js.js")])
    print("== CPython ==", flush=True)
    res["CPython"] = one_shot(["python", os.path.join(HERE, "all_py.py")], n=3)
    print("== Vylog JIT ==", flush=True)
    res["Vylog-JIT"] = vylog_jit()
    print("== Vylog AOT ==", flush=True)
    res["Vylog-AOT"] = vylog_aot()

    order = ["C", "Rust", "Go", "LuaJIT", "Node", "CPython", "Vylog-JIT", "Vylog-AOT"]
    print()
    print("### 各用例耗时 (ms, min-of-N)")
    head = f"{'impl':<12}" + "".join(f"{c:>12}" for c in CASES)
    print(head)
    print("-" * len(head))
    for name in order:
        d = res.get(name) or {}
        row = f"{name:<12}"
        for c in CASES:
            v = d.get(c)
            row += f"{v/1e6:>12.3f}" if v else f"{'-':>12}"
        print(row)

    print()
    print("Vylog-JIT 口径: " + ", ".join(f"{c}={MODE.get(c,'-')}" for c in CASES))

    print()
    print("### x Vylog-JIT (>1 = Vylog slower)")
    head = f"{'impl':<12}" + "".join(f"{c:>12}" for c in CASES)
    print(head)
    print("-" * len(head))
    base = res.get("Vylog-JIT") or {}
    for name in order:
        d = res.get(name) or {}
        row = f"{name:<12}"
        for c in CASES:
            v, b = d.get(c), base.get(c)
            row += f"{v/b:>11.2f}x" if (v and b) else f"{'-':>12}"
        print(row)

    import json
    with open(os.path.join(HERE, "result_seven.json"), "w", encoding="utf-8") as f:
        json.dump({k: {c: (v.get(c) if v else None) for c in CASES}
                   for k, v in res.items()}, f, ensure_ascii=False, indent=1)
    print()
    print("saved -> result_seven.json")

if __name__ == "__main__":
    main()
