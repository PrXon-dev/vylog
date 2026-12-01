var n = 2000000
var i = 0
var s = 0
i = 0
while i < n {
  s = i*i
  s = s*3 + 7
  s = s*5 - 11
  s = s*7 + 13
  s = s*9 - 17
  s = s*11 + 19
  s = s*13 - 23
  s = s*15 + 29
  i = i + 1
}
print s
