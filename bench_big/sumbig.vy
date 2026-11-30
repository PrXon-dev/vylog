; 纯算术：s += i*i，12 亿轮
var n = 1200000000
var i = 0
var s = 0
for i < n {
    s = s + i * i
    i = i + 1
}
print s
