#!/usr/bin/env python3
"""
编译期防线的变异测试。

对每个注入的 bug：备份源文件 -> 打补丁 -> 重编 -> 跑用例 ->
记录「验证遍是否报错 / 输出是否正确 / 是否超时」-> 恢复。

两条踩过的教训，都写进了用例设计里：

1. 注入点必须落在**实际执行的代码路径**上。
   第一次把 bug 注入到 `muli` 发射处，而 opt2.vy 走 `maddi` 快路径，
   那段代码根本没执行 —— 当时的「漏检」是假的。

2. 注入点必须在**最后一个能改写该字段的地方之后**。
   把越界值写进 `C_NEXT`、又在 `hl_emit` 之后立刻加，会被紧接着的
   `hl_fixup` 覆盖回正确值，注入形同虚设。

所以每个用例先跑干净基线，基线不对就停下。
"""
import os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'src')
EXE = os.path.join(SRC, 'vylog.exe')
FASM = os.path.join(ROOT, 'tools', 'FASM.EXE')

MUTANTS = [
    # 1) 槽号越界：改 .emit 的 A 目标，opt2 必然走这条
    ('槽号越界（maddi 的 A +100）', 'vylog_hl.asm',
     ".emit:  mov     r8, r12\n        mov     r9, r14\n        call    hl_emit",
     ".emit:  lea     r8, [r12+100]\n        mov     r9, r14\n        call    hl_emit",
     'bench_vs/opt2.vy', '1499998500000', '验证遍 VF_SLOT'),

    # 2) 格数算错一格：压实后 n 少 1，必然造成跳转目标 == n（越界）
    ('压实后格数少 1', 'vylog_opt.asm',
     ".m1d:   mov     [g_hl_n], r13",
     ".m1d:   mov     [g_hl_n], r13\n        dec     qword [g_hl_n]",
     'bench_vs/opt4.vy', '499999500000', '验证遍 VF_TGT'),

    # 3) 重编号整体偏移一格：所有目标仍是合法格号，验证遍抓不到
    ('重编号整体偏移一格', 'vylog_opt.asm',
     "        mov     rax, [g_opt_mapbuf+rax]\n        ret",
     "        mov     rax, [g_opt_mapbuf+rax]\n        inc     rax\n        ret",
     'bench_vs/biz.vy', '138500000', '输出/超时（验证遍抓不到）'),
]


def build():
    r = subprocess.run([sys.executable, os.path.join(ROOT, 'build.py')],
                       capture_output=True, text=True, cwd=ROOT)
    if r.returncode != 0:
        return False
    r = subprocess.run([FASM, 'src/vylog_all.asm', 'src/vylog.exe'],
                       capture_output=True, text=True, cwd=ROOT)
    return r.returncode == 0 and 'error' not in r.stdout.lower()


def run_case(case, timeout=25):
    try:
        r = subprocess.run([EXE, '-f', os.path.join(ROOT, case)],
                           capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 'TIMEOUT', ''
    out = r.stdout
    if 'verify failed' in out:
        m = re.search(r'verify failed at cell (\d+)\s+kind=(\d+)\s+op=(\d+)', out)
        return 'VERIFY', m.group(0) if m else 'verify failed'
    m = re.search(r'^  output:(.*)$', out, re.M)
    if m:
        return 'OUTPUT', m.group(1).strip()
    if 'compile error' in out:
        i = out.index('compile error')
        return 'CERROR', out[i:i + 100].replace('\n', ' ')
    return 'UNKNOWN', out[-150:].replace('\n', ' ')


def main():
    if not build():
        print('基线构建失败')
        return
    print('== 基线（干净构建） ==')
    ok_all = True
    for name, f, old, new, case, want, how in MUTANTS:
        k, d = run_case(case)
        good = (k == 'OUTPUT' and d == want)
        ok_all &= good
        print(f'  {case:22s} {k:8s} {d}  {"OK" if good else "**基线坏**"}')
    if not ok_all:
        print('基线不对，停止（否则所有结论都不成立）')
        return

    backups = {}
    results = []
    for name, f, old, new, case, want, how in MUTANTS:
        path = os.path.join(SRC, f)
        if f not in backups:
            backups[f] = open(path, encoding='utf-8').read()
        text = backups[f]
        if text.count(old) != 1:
            print(f'[SKIP] {name}: 匹配点 {text.count(old)} 个')
            continue
        open(path, 'w', encoding='utf-8', newline='').write(text.replace(old, new, 1))

        built = build()
        if not built:
            print(f'[BUILD-FAIL] {name}')
            open(path, 'w', encoding='utf-8', newline='').write(backups[f])
            results.append((name, 'BUILD-FAIL', '', how))
            continue

        kind, detail = run_case(case)
        wrong = kind == 'OUTPUT' and detail != want
        results.append((name, kind, detail, how))

        print(f'\n=== {name} ===')
        print(f'  用例 {case}')
        print(f'  结果 {kind}  {detail}')
        print(f'  验证遍报错 {"是" if kind == "VERIFY" else "否"}'
              f' | 输出错误 {"是" if wrong else "否"}'
              f' | 超时 {"是" if kind == "TIMEOUT" else "否"}')
        print(f'  预期由「{how}」抓到 -> {"抓到" if (kind in ("VERIFY","TIMEOUT","CERROR") or wrong) else "**漏检**"}')

        open(path, 'w', encoding='utf-8', newline='').write(backups[f])

    for f, txt in backups.items():
        open(os.path.join(SRC, f), 'w', encoding='utf-8', newline='').write(txt)
    print(f'\n恢复构建: {"ok" if build() else "FAILED"}')

    print('\n== 汇总 ==')
    for n, k, d, h in results:
        verdict = '抓到' if (k in ('VERIFY', 'TIMEOUT', 'CERROR') or (k == 'OUTPUT' and d != '')) else '漏检'
        print(f'  {n:26s} {k:10s} 预期:{h}')


if __name__ == '__main__':
    main()
