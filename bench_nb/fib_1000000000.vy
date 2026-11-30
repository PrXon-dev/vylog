var n = 1000000000
var a = 0
var b = 1
var i = 0
while i < n {
  var t = a + b
  a = b
  b = t
  i = i + 1
}
print a
