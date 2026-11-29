; nsieve —— 与 Go 官方实现同构（零页语义，免填充循环）
; Go:  flags := make([]bool,n)  -> 全 0，标记合数为 true
; 这里：scratch 是 VirtualAlloc 的零页，同样全 0
;   若 flags[i]==0 -> count++, 把 i 的倍数置 1
var ms = [160000, 80000, 40000]
var flags = u8[200000]
var t = 0
var m = 0
var count = 0
var i = 0
var j = 0

while t < 3 {
    m = ms[t]

    count = 0
    i = 2
    while i < m {
        if flags[i] == 0 {
            count = count + 1
            j = i + i
            while j < m {
                flags[j] = 1
                j = j + i
            }
        }
        i = i + 1
    }

    print m, count
    t = t + 1
}
