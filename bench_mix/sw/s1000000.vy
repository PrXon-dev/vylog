var n = 1000000
var i = 0
var a = w[1048576]
i = 0
while i < n {
  a[i] = i*i
  a[i] = a[i]*3
  a[i] = a[i] + 7
  a[i] = a[i]*5
  a[i] = a[i] + i
  i = i + 1
}
var k = 0
i = 0
while i < n { k = k + a[i]  i = i + 1 }
print k
