var a = 0
var primes = [2, 3, 5, 7, 11, 13]
var hist = u8[16]
var i = 0
for i < 6 {
    a = a + primes[i]
    hist[i % 16] = hist[i % 16] + 1
    i = i + 1
}
print a, hist[2]
