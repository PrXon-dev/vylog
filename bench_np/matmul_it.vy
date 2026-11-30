; 矩阵乘法：64x64，整数。BLAS 出场。
var N = 64
var a = w[4096]
var b = w[4096]
var c = w[4096]
var i = 0
var j = 0
var k = 0
var s = 0
var IT = 100
var it = 0

i = 0
while i < N {
  j = 0
  while j < N {
    a[i * N + j] = (i * 7 + j * 13) % 100
    b[i * N + j] = (i * 11 + j * 17) % 100
    j = j + 1
  }
  i = i + 1
}

it = 0
while IT > it {
i = 0
while i < N {
  j = 0
  while j < N {
    s = 0
    k = 0
    while k < N {
      s = s + a[i * N + k] * b[k * N + j]
      k = k + 1
    }
    c[i * N + j] = s
    j = j + 1
  }
  i = i + 1
}
it = it + 1
}
print c[0], c[4095]
