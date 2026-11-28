; ---- 计算核心：运行期生成，绕过编译器的 10 槽限制 ----
;
; 编译器只给 10 个常驻寄存器（r0..r9），第 11 个变量起就退回
; lda / addi / sta 三条格（见 u16.vy：87 格、2.19 格/工作项）。
;
; 但 emit 造出来的格子可以点名任意槽 0..15。所以这里用 14 条链
; 全部落在槽 2..15 上，每条链每轮只花 1 格：
;   14 格 addi + 1 格 i+=1 + 1 格 i<n + 1 格回跳 = 17 格 / 14 项
;   = 1.21 格/工作项
;
; 这就是「主循环暴露给用户」的实际收益：不是比 Go 快，
; 而是用户能自己决定往表里塞什么，编译器的限制可以被绕过。
var n = 1000000
var i = 0
var head = 0
var c = 0
var ex = 0

head = emit(addi, 2, 3)
emit(addi, 3, 3)
emit(addi, 4, 3)
emit(addi, 5, 3)
emit(addi, 6, 3)
emit(addi, 7, 3)
emit(addi, 8, 3)
emit(addi, 9, 3)
emit(addi, 10, 3)
emit(addi, 11, 3)
emit(addi, 12, 3)
emit(addi, 13, 3)
emit(addi, 14, 3)
emit(addi, 15, 3)
emit(addi, 1, 1)
c = emit(lt, 1, 0)
patch c, 5, head

ex = emit(add, 2, 3)
emit(add, 2, 4)
emit(add, 2, 5)
emit(add, 2, 6)
emit(add, 2, 7)
emit(add, 2, 8)
emit(add, 2, 9)
emit(add, 2, 10)
emit(add, 2, 11)
emit(add, 2, 12)
emit(add, 2, 13)
emit(add, 2, 14)
emit(add, 2, 15)
emit(out, 2, 0)
emit(halt, 0, 0)
patch c, 6, ex

jump head
