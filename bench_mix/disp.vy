; 混合负载 1：多态分派（if/else 链，进 JIT）
; 与 mix.c 的 bench_dispatch 同工作量：20 万元素，tag 由 LCG 决定，四路各 ~25%
var n = 200000
var i = 0
var acc = 0
var s = 88172645463325252
var t = 0
var ty = u8[262144]
var a = w[262144]
var b = w[262144]

while i < n {
  s = s*6364136223846793005 + 1442695040888963407
  t = (s/8192) - ((s/8192)/4)*4
  ty[i] = t
  a[i] = i + 1
  b[i] = i + 2
  i = i + 1
}

i = 0
while i < n {
  t = ty[i]
  if t == 0 {
    acc = acc + a[i]*b[i]
  } else {
    if t == 1 {
      acc = acc + a[i] + b[i]
    } else {
      if t == 2 {
        acc = acc + a[i] - b[i]
      } else {
        acc = acc + a[i]
      }
    }
  }
  i = i + 1
}
print acc
