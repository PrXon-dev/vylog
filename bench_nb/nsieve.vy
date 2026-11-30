; n-sieve（benchmarks game 经典项）：筛 n 以内的素数个数
var n     = 0
var i     = 0
var k     = 0
var count = 0
var flags = u8[2000000]

n = 1000000
i = 2
while i < n {
  flags[i] = 1
  i = i + 1
}

i = 2
while i < n {
  if flags[i] == 1 {
    k = i + i
    while k < n {
      flags[k] = 0
      k = k + i
    }
    count = count + 1
  }
  i = i + 1
}
print count
