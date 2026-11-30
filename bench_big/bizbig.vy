; 分支密集：每轮 4 个条件 + 一次常数取模，3 亿轮
var n     = 300000000
var i     = 0
var total = 0
var tmp   = 0
var amt   = 0
for i < n {
    tmp = i * 37 + 11
    amt = tmp - tmp / 100 * 100
    if amt < 20 { total = total + amt * 3 }
    if amt < 50 { total = total + amt * 2 }
    if amt < 80 { total = total + amt }
    if amt > 90 { total = total + 5 }
    total = total + 7
    i = i + 1
}
print total
