#!/bin/bash
# 结构差异组：这些场景其他语言「结构上做不到」。
# 对手是「语言没有办法表达」，不是「编译器不够聪明」。
cd "$(dirname "$0")" || exit 1
N=${N:-9}

echo "=== 结构差异组 (Vylog min-of-$N) ==="
echo
echo "说明：C/Go 侧写的是诚实的等价方案——把程序当数据，每步 switch 分派。"
echo "     它们不能跳到运行期算出的位置，也不能改写已编译好的代码。"
echo

for f in diff1 diff2 diff3 search gen14; do
  best=999999999999
  for i in $(seq 1 $N); do
    ns=$(../src/vylog.exe -f $f.vy 2>&1 | grep "elapsed" | grep -oE "[0-9]+" | head -1)
    if [ -n "$ns" ] && [ "$ns" -lt "$best" ]; then best=$ns; fi
  done
  out=$(../src/vylog.exe -f $f.vy 2>&1)
  st=$(echo "$out" | grep -E '^  steps:' | tr -d ' ' | cut -d: -f2)
  cy=$(echo "$out" | grep "TSC cycles" | grep -oE "[0-9]+")
  r=$(echo "$out" | grep -E '^  output:' | sed 's/^  output://')
  echo "$f $best $st $cy $r"
done | awk '{printf "%-7s %8.3f ms  steps=%-10s cyc=%-11s cyc/step=%.2f  result=%s\n", $1, $2/1000000, $3, $4, $4/$3, $5}'

echo
echo "--- C 与 Go 的等价实现（diff1，同工作量）"
if [ -x ./interp_c.exe ]; then ./interp_c.exe | tail -1; else echo "  interp_c.exe 未构建：gcc -O2 -o interp_c.exe interp_diff.c"; fi
if [ -x ./interp_go.exe ]; then ./interp_go.exe | tail -1; else echo "  interp_go.exe 未构建：go build -o interp_go.exe interp_diff.go"; fi
