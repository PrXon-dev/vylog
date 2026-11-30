; 矩阵乘法 64x64 int，100 轮，走 AVX2 批处理核心
var N = 64
var IT = 100
var a = w[4096]
var b = w[4096]
var c = w[4096]
var i = 0
var j = 0
var it = 0
var r = 0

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
  r = matmul(c, a, b, N)
  it = it + 1
}
print c[0], c[4095]
