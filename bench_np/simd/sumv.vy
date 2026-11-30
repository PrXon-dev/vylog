; 归约：s = sum(a)  100 轮，走 AVX2 批处理核心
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
  s = sumv(a, N)
  it = it + 1
}
print s
