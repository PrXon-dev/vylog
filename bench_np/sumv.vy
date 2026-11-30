; 向量化友好归约：s = sum(a[i])，可并行可 SIMD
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
    s = s + a[i]
    i = i + 1
  }
  it = it + 1
}
print s
