; nsieve —— benchmarksgame 官方用例（纯整数，可移植）
; 对照 bench/algorithm/nsieve/1.c
; 官方要跑三档 m = 10000 << (n-i)，n=4 时即 160000 / 80000 / 40000
; 期望输出：
;   Primes up to   160000    14683
;   Primes up to    80000     7837
;   Primes up to    40000     4203
;
; 注意：Vylog 的数组元素是 64 位字，C 版是 1 字节。
; 同样一次筛选，这里的内存流量是 C 的 8 倍 —— 这是语义决定的，不是实现缺陷。

var ms = [160000, 80000, 40000]
var flags = u8[200000]   ; 字节数组：每元素 1 字节，16 万只需 160KB（进 L2）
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
