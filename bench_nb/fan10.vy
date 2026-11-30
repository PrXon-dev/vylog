; fannkuch(n) redux。perm1/cnt 迭代版，严格照 benchmarks-game 参考实现。
var n = 10
var perm  = w[16]
var perm1 = w[16]
var cnt   = w[16]
var r = 0
var i = 0
var k = 0
var t = 0
var flips = 0
var maxflips = 0
var checksum = 0
var it = 0
var p0 = 0
var half = 0
var lo = 0
var again = 1

i = 0
while i < n {
  perm1[i] = i
  i = i + 1
}
r = n

while again == 1 {
  again = 0

  ; ---- 把 r 降到 1，顺手重置 cnt ----
  while r > 1 {
    cnt[r-1] = r
    r = r - 1
  }

  ; ---- 数翻转 ----
  i = 0
  while i < n {
    perm[i] = perm1[i]
    i = i + 1
  }
  flips = 0
  while perm[0] != 0 {
    k = perm[0] + 1
    i = 0
    half = k / 2
    while i < half {
      lo = k - 1 - i
      t = perm[i]
      perm[i] = perm[lo]
      perm[lo] = t
      i = i + 1
    }
    flips = flips + 1
  }

  if flips > maxflips { maxflips = flips }
  if it % 2 == 0 {
    checksum = checksum + flips
  } else {
    checksum = checksum - flips
  }
  it = it + 1

  ; ---- 生成下一个排列 ----
  ; 关键：r 没到 n 才能继续；否则全部 n! 个排列已经走完。
  if r != n {
    p0 = perm1[0]
    i = 0
    while i < r {
      perm1[i] = perm1[i+1]
      i = i + 1
    }
    perm1[r] = p0
    r = r + 1
    cnt[r-1] = cnt[r-1] - 1
    if cnt[r-1] > 0 {
      r = r - 1
      again = 1
    } else {
      ; 进位：把更高的位重置
      again = 1
    }
  }
}
print checksum, maxflips, it
