; fannkuch-redux —— benchmarksgame 官方用例（纯整数，单线程版）
; 对照 bench/algorithm/fannkuch-redux/1.c 与 D 单线程版（fannkuch-redux_1.d）
;
; 关键约束（Vylog 特有，写错就会算错且不报错）：
;   Vylog 的数组下标掩码是 SCRATCH_W-1（1M），不是「数组长度-1」。
;   越界访问不会崩溃、也不会回绕到数组自身，而是静默落到物理上相邻的
;   另一个数组上。所以这里所有数组都必须开 32 个元素（D 原版同款），
;   保证 perm1[r] / perm1[n] 这类「合法但超出逻辑长度」的读落在本数组内。
;
; 期望输出（n=7）：228 / Pfannkuchen(7) = 16
; 官方 3.go 并行版输出格式不同，这里对齐 D 单线程版的 checksum 语义。

var perm1 = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
var perm  = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
var count = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]

var n = 7
var r = 7
var i = 0
var j = 0
var k = 0
var k2 = 0
var tmp = 0
var flips = 0
var maxflips = 0
var permcount = 0
var chk = 0
var perm0 = 0
var done = 0

; perm1[k] = k, 0..31（D 版 iota(32)）
i = 0
while i < 32 {
    perm1[i] = i
    i += 1
}

while done == 0 {
    ; 重建 count 栈
    while r > 1 {
        count[r-1] = r
        r -= 1
    }

    ; perm = perm1
    i = 0
    while i < n {
        perm[i] = perm1[i]
        i += 1
    }

    ; 数这一次排列的翻转次数
    flips = 0
    k = perm[0]
    while k != 0 {
        k2 = (k+1) / 2
        i = 0
        while i < k2 {
            j = k - i
            tmp = perm[i]
            perm[i] = perm[j]
            perm[j] = tmp
            i += 1
        }
        flips += 1
        k = perm[0]
    }

    if flips > maxflips { maxflips = flips }
    ; 偶数次排列加、奇数次减
    if permcount % 2 == 0 { chk += flips } else { chk -= flips }

    ; 下一个排列
    while 1 == 1 {
        if n == r { done = 1; break }
        perm0 = perm1[0]
        i = 0
        while i < r {
            perm1[i] = perm1[i+1]
            i += 1
        }
        perm1[r] = perm0
        count[r] -= 1
        if count[r] > 0 { break }
        r += 1
    }
    permcount += 1
}

print chk, maxflips
