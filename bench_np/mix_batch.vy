; 混合型：热标量循环（这才是解释器吃亏的地方）+ 一次 batch 调用
var R = 20000
var N = 4096
var a = w[4096]
var b = w[4096]
var c = w[4096]
var i = 0
var r = 0
var s = 0
var t = 0
i = 0
while i < N {
  a[i] = (i * 7919) % 1000
  b[i] = (i * 104729) % 1000
  i = i + 1
}
r = 0
while r < R {
  i = 0
  s = 0
  while i < 64 {
    s = s + a[i] * b[i] + (i % 7)
    i = i + 1
  }
  t = t + s
  r = r + 1
}
t = t + a[0] + b[0] + c[0]
print t
