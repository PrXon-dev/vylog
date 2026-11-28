; ---- diff 模式：内核是数据，跑到一半被改写 ----
; 内核 c0..c2 是运行期生成的格子，编译期并不存在。
; 每轮开始前改掉内核里的常数，再跳进去跑；跑完回编译好的程序。
; Go 做不到：编译好的循环体不能中途换掉，只能退回「从数据结构解释执行」。
var s = 0
var cnt = 0
var n = 200000
var round = 0
var c0 = 0
var c1 = 0
var c2 = 0
var back = 0

c0 = emit(addi, 0, 1)        ; s += <常数，每轮 patch>
c1 = emit(addi, 1, 1)        ; cnt += 1
c2 = emit(lt, 1, 2)          ; cnt < n ?
patch c2, 5, c0              ; 真 -> 回 c0

back = cell()                ; 编译期抓到下一格 = for 条件的第一格
patch c2, 6, back            ; 假 -> 回主程序

for round < 4 {
    cnt = 0
    patch c0, 2, round       ; 常数 = 0,1,2,3
    round = round + 1
    jump c0
}
print s
