; 混合负载 3：指针追逐（下标链 + 随机化顺序）
; 与 mix.c 的 bench_chase 同工作量：20 万节点，Fisher-Yates 打乱链接，走一圈
var n = 200000
var i = 0
var k = 0
var j = 0
var p = 0
var acc = 0
var s = 2463534242
var t = 0
var nxt = w[262144]
var val = w[262144]

while i < n {
  nxt[i] = i
  val[i] = i*2 + 1
  i = i + 1
}

i = n - 1
while i > 0 {
  s = s*6364136223846793005 + 1442695040888963407
  j = (s/4096) - ((s/4096)/(i+1))*(i+1)
  t = nxt[i]
  nxt[i] = nxt[j]
  nxt[j] = t
  i = i - 1
}

p = 0
while k < n {
  p = nxt[p]
  acc = acc + val[p]
  k = k + 1
}
print acc
