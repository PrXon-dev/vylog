; core.vy 的合规版：6 个标量（n、i、a..d），不超规格预算
var n = 200000
var i = 0
var a = 1
var b = 2
var c = 3
var d = 4
for i < n {
    a = a * 1664525 + 1013904223
    b = b * 1664525 + 1013904223
    c = c * 1664525 + 1013904223
    d = d * 1664525 + 1013904223
    i = i + 1
}
print a + b + c + d
