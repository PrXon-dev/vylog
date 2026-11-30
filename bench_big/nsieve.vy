; nsieve · n = 7000000，与 bench_big/nsieve.c 逐字同算法
var n     = 7000000
var i     = 0
var k     = 0
var count = 0
var flags = u8[7000000]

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
