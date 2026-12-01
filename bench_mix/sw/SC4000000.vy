; 计算密集型：每轮 12 次乘加，只写一次数组。用来量「纯算力」的多核曲线，
; 与 cscale.exe 的 comp 对照。
var n = 4000000
var i = 0
var s = 0
var a = w[1048576]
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
  s = s*17 - 31
  s = s*19 + 37
  s = s*21 - 41
  s = s*23 + 43
  a[i] = s
  i = i + 1
}
var k = 0
i = 0
while i < n { k = k + a[i]  i = i + 1 }
print k
