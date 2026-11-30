var n = 10000000
var i = 0
var j = 0
var s = 0
var a = [1, 2, 3, 4, 5, 6, 7, 8]
for i < n {
    s = s + a[j]
    j = j + 1
    if j == 8 {
        j = 0
    }
    i = i + 1
}
print s
