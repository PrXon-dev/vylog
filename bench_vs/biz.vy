var n = 2000000
var i = 0
var total = 0
var amt = 0
var tmp = 0
for i < n {
    tmp = i * 37 + 11
    amt = tmp - (tmp / 100) * 100
    if amt < 20 {
        total = total + amt * 3
    }
    if amt < 50 {
        total = total + amt * 2
    }
    if amt < 80 {
        total = total + amt
    }
    if amt > 90 {
        total = total + 5
    }
    total = total + 7
    i = i + 1
}
print total
