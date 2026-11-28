#!/bin/bash
# min-of-N TSC measurement. min is the best estimator of uninterrupted time
# on a loaded machine; median is polluted by preemption.
N=${N:-15}
exe=src/vylog.exe
for f in "$@"; do
  case "$f" in
    bubble) p=bubble.vy ;;
    *) p=bench_vs/$f.vy ;;
  esac
  vals=$(for i in $(seq 1 $N); do
    $exe -f "$p" 2>&1 | grep "TSC cycles" | grep -oE "[0-9]+"
  done)
  echo "$vals" | sort -n | awk -v n="$f" -v k="$N" '{a[NR]=$1} END{printf "%-8s min=%-12d p25=%-12d\n", n, a[1], a[int(NR/4)+1]}'
done
