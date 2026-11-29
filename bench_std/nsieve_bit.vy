; nsieve —— benchmarksgame 官方用例（纯整数，可移植）
; 对照 bench/algorithm/nsieve/1.c
; 官方要跑三档 m = 10000 << (n-i)，n=4 时即 160000 / 80000 / 40000
; 期望输出：
;   Primes up to   160000    14683
;   Primes up to    80000     7837
;   Primes up to    40000     4203
;
; 位图版本：每个元素 1 bit，16 万数只占 25KB。
; 相比 u8（160KB）内存流量再降 8 倍，整块筛表能躺在 L1/L2 里。
; 语义上 flags[i] = 1 对应 bts，= 0 对应 btr（无条件清位，不读源值）。

var ms = [160000, 80000, 40000]
var flags = bit[200000]
var t = 0
var m = 0
var count = 0
var i = 0
var j = 0

while t < 3 {
    m = ms[t]

    i = 0
    while i < m {
        flags[i] = 1
        i = i + 1
    }

    count = 0
    i = 2
    while i < m {
        if flags[i] == 1 {
            count = count + 1
            j = i + i
            while j < m {
                flags[j] = 0
                j = j + i
            }
        }
        i = i + 1
    }

    print m, count
    t = t + 1
}
