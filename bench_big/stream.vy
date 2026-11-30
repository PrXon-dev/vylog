; 内存流式：1M 字数组，跑 1000 遍求和（10 亿次 load）
var n   = 1000000
var a   = w[1000000]
var i   = 0
var r   = 0
var s   = 0
i = 0
while i < n {
    a[i] = i * 2654435761 + 1
    i = i + 1
}
r = 0
while r < 1000 {
    i = 0
    while i < n {
        s = s + a[i] + r
        i = i + 1
    }
    r = r + 1
}
print s
