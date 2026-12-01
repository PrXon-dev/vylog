var n = 3000000
var i = 0
var o = w[3600000]
i = 0
while i < n {
  o[i] = i*3 + 7
  o[i] = o[i]*5 - 11
  o[i] = o[i]*7 + 13
  i = i + 1
}
var k = 0
i = 0
while i < n { k = k + o[i]  i = i + 1 }
print k
