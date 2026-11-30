; 元素级：c[i] = a[i] + b[i]*2  —— numpy 的看家本领
var N = 50000
var IT = 100
var a = w[50000]
var b = w[50000]
var c = w[50000]
var i = 0
var it = 0

i = 0
while i < N {
  a[i] = (i * 7919) % 1000
  b[i] = (i * 104729) % 1000
  i = i + 1
}

it = 0
while IT > it {
  i = 0
  while N > i {
    c[i] = a[i] + b[i] * 2
    i = i + 1
  }
  it = it + 1
}
print c[0], c[49999]
