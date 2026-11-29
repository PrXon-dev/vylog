; 库 = 一段预编译格区 + 一条约定。没有对象、没有调用帧、没有栈。
;
; 这套语言没有函数，但有 emit / patch / jmpi —— 它们合起来就是汇编器。
; 库不是"被调用的一段代码"，而是"表上的一段格子 + 槽号约定"。
;
; ABI（本程序约定，写在库头，调用方照抄）：
;   槽 3 = 返回格号（调用方写，库尾 jmpi 3 跳回）
;   槽 4 = 参数 a
;   槽 5 = 参数 b
;   返回时槽 4 = 结果
;
; 槽 3/4/5 是编译器分配的常驻寄存器（NREG=6，槽 0..5），
; 参数住在寄存器里，库的每次读写都不进内存。
var s0 = 0
var s1 = 0
var s2 = 0
var ra = 0        ; 槽 3：返回格号
var a  = 0        ; 槽 4：参数 a / 结果
var b  = 0        ; 槽 5：参数 b
var L  = 0
var g1 = 0
var g3 = 0
var g5 = 0
var ex = 0

; ---- 库体：7 格 ----
L  = emit(lt, 4, 5)      ; +0: a<b ?
g1 = emit(lt, 5, 4)      ; +1: b<a ?
g3 = emit(sub, 5, 4)     ; +2: b -= a
     emit(jmp, 0, 0)     ; +3: 回 L
g5 = emit(sub, 4, 5)     ; +4: a -= b
     emit(jmp, 0, 0)     ; +5: 回 L
ex = emit(jmpi, 3, 0)    ; +6: 返回到槽 3

patch L, 5, g3
patch L, 6, g1
patch g1, 5, g5
patch g1, 6, ex
patch L+3, 3, L
patch L+5, 3, L

; ---- 调用 ----
ra = cell(@after)
a = 48
b = 18
jump L

@after:
print a
