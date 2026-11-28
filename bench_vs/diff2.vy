; ---- 自演化内核：循环体在跑的过程中改写自己 ----
; 内核是一条运行期生成的直线块：addi 累加 + 一个出口 jmp。
; 每 100000 轮把 addi 的常数换掉（3 -> 7 -> 11 -> 15），再跳回块首。
; 块尾 next 由程序自己 patch 指回循环条件。
;
; Go 做不到：编译好的循环体不能中途换掉，诚实的等价写法只能是
; 「每轮从数据结构读操作码再 switch」= 退回解释器（bench_vs/interp.go）。
;
; 变量顺序 = 槽号：acc=0 n=1 i=2 k=3 hot=4 head=5 exit=6 back=7
var acc = 0
var n = 400000
var i = 0
var k = 3
var hot = 0
var head = 0
var exit = 0
var back = 0

head = emit(addi, 0, 3)      ; acc += 3（槽 0 = acc）
exit = emit(jmp, 0, 0)       ; 内核出口
back = cell()
patch exit, 3, back

for i < n {
    hot = hot + 1
    if hot == 100000 {
        k = k + 4
        patch head, 2, k
        hot = 0
    }
    i = i + 1
    jump head
}
print acc
