; 混合负载 2b：同样的算法，但节点是**交错存放**的（AoS），和 C 的 struct 同形。
;   nd[2i]   = v
;   nd[2i+1] = next
; 与 churn.vy 唯一的差别是内存形态：那边是两条独立数组（SoA），每次访问碰两条
; 缓存行；这边碰一条。两个数一比，就是「内存形态税」。
var n = 200000
var freehead = 0 - 1
var live = 0 - 1
var cnt = 0
var x = 0
var acc = 0
var wave = 0
var i = 0
var p = 0
var q = 0
var nd = w[400000]

i = 0
p = 0
while i < n {
  nd[p] = i
  nd[p+1] = freehead
  freehead = p
  i = i + 1
  p = p + 2
}

wave = 0
while wave < 8 {
  live = 0 - 1
  cnt = 0
  while cnt < n {
    x = freehead
    nd[x] = nd[x]*3 + wave
    freehead = nd[x+1]
    nd[x+1] = live
    live = x
    cnt = cnt + 1
  }
  while live != (0 - 1) {
    x = live
    acc = acc + nd[x]
    live = nd[x+1]
    nd[x+1] = freehead
    freehead = x
  }
  wave = wave + 1
}
print acc
