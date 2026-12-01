#!/bin/bash
# 同表对比：FASM 纯解释器 vs C 引擎
#
# 口径：同一份 -dumpimg= 导出的格子镜像、同一条停机路径。
# 关掉 -hotoff 就关掉了 tier-up，否则 FASM 那边热循环会在 1000 步后被编成
# 原生码——那比的就不是引擎，而是「有 JIT」和「没 JIT」。
cd /d/Coding/System/VylogNew || exit 1

printf "%-8s %12s %12s %8s %12s %8s\n" "case" "fasm(ns)" "c(ns)" "c/fasm" "steps" "cells"

for f in sum biz arr core; do
  [ -f "bench_vs/_img_$f.bin" ] || ./src/vylog.exe "-dumpimg=bench_vs/_img_$f.bin" "bench_vs/$f.vy" >/dev/null 2>&1

  fa=999999999
  for i in 1 2 3 4 5; do
    v=$(./src/vylog.exe -nocomp -hotoff "bench_vs/$f.vy" 2>&1 \
        | grep -oE "elapsed \(ns\): [0-9]+" | grep -oE "[0-9]+")
    [ -n "$v" ] && [ "$v" -lt "$fa" ] && fa=$v
  done

  cv=999999999
  for i in 1 2 3 4 5; do
    v=$(./src/c/vylog_c.exe "bench_vs/_img_$f.bin" 1 2>/dev/null \
        | grep "C engine" | grep -oE "[0-9]+\.[0-9]+")
    v=$(awk -v x="$v" 'BEGIN{printf "%d", x*1000000}')
    [ -n "$v" ] && [ "$v" -lt "$cv" ] && cv=$v
  done

  info=$(./src/vylog.exe -nocomp -hotoff "bench_vs/$f.vy" 2>&1)
  st=$(echo "$info" | grep -oE "^  steps: [0-9]+" | grep -oE "[0-9]+")
  ce=$(echo "$info" | grep -oE "^  cells: [0-9]+" | grep -oE "[0-9]+")
  rat=$(awk -v c="$cv" -v f="$fa" 'BEGIN{printf "%.2f", c/f}')
  printf "%-8s %12s %12s %8s %12s %8s\n" "$f" "$fa" "$cv" "$rat" "$st" "$ce"
done
