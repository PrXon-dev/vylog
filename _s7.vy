var i = 0
var k = 0
while i < 10 {
    i = i + 1
    if i == 3 { continue }
    if i > 6 { break }
    k = k + 1
}
print i, k
var bits = bit[64]
bits[5] = 1
print bits[5]
