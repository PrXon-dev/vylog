var a = 3
var b = 4
var c = 0
var i = 0
var k = 0

c = a + b
print c               ; 7
c = a * b
print c               ; 12
c = a - b
print c               ; -1
c = 17 / 5
print c               ; 3
c = 17 % 5
print c               ; 2

if a < b && b > 0 {
    print 1
} else {
    print 0
}
if a > b || a == 3 {
    print 2
}

while i < 10 {
    i = i + 1
    if i == 3 { continue }
    if i > 6 { break }
    k = k + 1
}
print i, k            ; 7 5

var arr = [10, 20, 30]
print arr[1]          ; 20
print len(arr)        ; 3

var h = u8[8]
h[0] = 200
print h[0]            ; 200

var bits = bit[64]
bits[5] = 1
print bits[5]         ; 1
print bits[6]         ; 0

c = 0
var tgt = 0
tgt = cell(@skip)
jump tgt
c = 999
@skip:
print c               ; 0
