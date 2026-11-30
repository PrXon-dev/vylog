; 顺序依赖归约：s = s*1.0001 + a[i] 形式（整数化：s = (s*10001)/10000 + a[i]）
; 每一轮的 s 依赖上一轮，无法向量化/并行化。
var N = 50000
var IT = 100
var a = w[50000]
var i = 0
var it = 0
var s = 0

i = 0
while i < N {
  a[i] = (i * 7919) % 1000
  i = i + 1
}

it = 0
while IT > it {
  s = 0
  i = 0
  while N > i {
    s = (s * 2 + a[i]) / 3
    i = i + 1
  }
  it = it + 1
}
print s
