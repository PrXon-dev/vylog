; Adam 定点，5 万参数 100 轮。初始化用纯算术公式，两边可逐位对齐。
var N = 50000
var IT = 100
var w = w[50000]
var g = w[50000]
var m = w[50000]
var v = w[50000]
var i = 0
var it = 0

i = 0
while i < N {
  w[i] = (i * 7919) % 1000
  g[i] = (i * 104729) % 1000
  i = i + 1
}

it = 0
while IT > it {
  i = 0
  while N > i {
    m[i] = (9 * m[i] + g[i]) / 10
    v[i] = (999 * v[i] + g[i] * g[i]) / 1000
    w[i] = w[i] + (m[i] / 10 + v[i] / 1000)
    i = i + 1
  }
  it = it + 1
}
print w[0], w[49999]
