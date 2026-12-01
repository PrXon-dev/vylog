; 最小程序：只有整数
print 1 + 2 * 3                 ; 7

var xs = [10, 20, 30]
print len(xs), xs[1]            ; 3 20

var s = 0
var i = 0
while i < len(xs) {
  s = s + xs[i]
  i = i + 1
}
print s                         ; 60
