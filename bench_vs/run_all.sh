#!/bin/bash
# 六语言跑分驱动：C / Go / Python / Node(V8) / LuaJIT / Vylog
# 每组跑 N 次取最小（min 不受系统抢占影响）。
cd "$(dirname "$0")" || exit 1
N=${N:-5}

run_once() {
  local lang=$1
  case $lang in
    C)      ./all_c.exe 3000000 ;;
    Go)     ./all_go.exe 3000000 ;;
    Python) python all_py.py ;;
    Node)   node all_js.js ;;
    LuaJIT) /d/Tools/luajit/bin/luajit.exe all_lua.lua ;;
  esac
}

echo "=== 六语言跑分 (min-of-$N) ==="
echo
for lang in C Go LuaJIT Node Python; do
  echo "--- $lang"
  best=""
  for i in $(seq 1 $N); do
    out=$(run_once "$lang" 2>/dev/null)
    if [ -z "$best" ]; then
      best="$out"
    else
      # 逐行取最小值
      best=$(paste <(echo "$best") <(echo "$out") | awk -F'\t' '{
        split($1,a," "); split($2,b," ");
        an=a[2]+0; bn=b[2]+0;
        print (an<bn ? $1 : $2)
      }')
    fi
  done
  echo "$best"
  echo
done

echo "--- Vylog"
for f in sum biz core arr; do
  best=999999999999
  for i in $(seq 1 15); do
    ns=$(../src/vylog.exe -f $f.vy 2>&1 | grep "elapsed" | grep -oE "[0-9]+" | head -1)
    if [ -n "$ns" ] && [ "$ns" -lt "$best" ]; then best=$ns; fi
  done
  r=$(../src/vylog.exe -f $f.vy 2>&1 | grep -E '^  output:' | sed 's/^  output://')
  printf "%-6s %12.3f ns  result=%s\n" "$f" "$best" "$r"
done
