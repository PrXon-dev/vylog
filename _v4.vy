var hist = u8[16]
var a = 7
var primes = [2, 3, 5, 7, 11, 13]
var i = 0
for i < 6 {
    var p = primes[i]
    hist[p % 16] = hist[p % 16] + 1
    i = i + 1
}
print hist[2], hist[3]
