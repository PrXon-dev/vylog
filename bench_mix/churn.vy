; 混合负载 2：短命节点 / 空闲链表
; 与 mix.c 的 bench_churn 同工作量：20 万节点 × 8 轮 acquire-fill-release
var n = 200000
var i = 0
var acc = 0
var wave = 0
var freehead = 0 - 1
var live = 0
var cnt = 0
var x = 0
var nxt = w[262144]
var val = w[262144]

while i < n {
  val[i] = i
  nxt[i] = freehead
  freehead = i
  i = i + 1
}

wave = 0
while wave < 8 {
  live = 0 - 1
  cnt = 0
  while cnt < n {
    x = freehead
    val[x] = val[x]*3 + wave
    freehead = nxt[x]
    nxt[x] = live
    live = x
    cnt = cnt + 1
  }
  while live != (0 - 1) {
    x = live
    acc = acc + val[x]
    live = nxt[x]
    nxt[x] = freehead
    freehead = x
  }
  wave = wave + 1
}
print acc
