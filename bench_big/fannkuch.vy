; fannkuch · n = 11，与 bench_big/fannkuch.c 逐字同算法
var n     = 11
var i     = 0
var j     = 0
var k     = 0
var t     = 0
var tmp   = 0
var chk   = 0
var cnt   = 0
var maxfl = 0
var flips = 0
var p     = u8[32]
var q     = u8[32]
var c     = u8[32]

i = 0
while i < n {
    p[i] = i
    i = i + 1
}
cnt = n

while cnt > 0 {
    k = p[0]
    i = 0
    while i < n {
    q[i] = p[i]
    i = i + 1
}
    flips = 0
    while k != 0 {
        j = 0
        t = k
        while j < t {
            tmp = q[j]
            q[j] = q[t]
            q[t] = tmp
            j = j + 1
            t = t - 1
        }
        k = q[0]
        flips = flips + 1
    }
    if flips > maxfl { maxfl = flips }
    if flips == 0 {
        chk = 0
        i = 1
        while i <= n {
            if i > 1 { chk = chk + 1 }
            if q[i - 1] != n - i { chk = n + 1 }
            i = i + 1
        }
        if chk != n { print -1, maxfl }
    }

    i = 1
    while i < n {
        c[i] = p[i]
        i = i + 1
    }
    cnt = cnt - 1
    k = c[n - 1]
    i = n - 1
    while cnt > 0 {
        if i == 0 { break }
        t = p[i]
        p[i] = p[i - 1]
        p[i - 1] = t
        cnt = cnt - 1
        k = k + 1
        if k < i { break }
        k = c[i - 1]
        i = i - 1
    }
    while i < n {
        p[i] = p[i + 1]
        i = i + 1
    }
    p[n - 1] = k
}
print maxfl
