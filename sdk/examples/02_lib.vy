; 库 = 一段格子 + 一条槽号约定
; ABI：槽 3 = 返回格号，槽 4 = 参数a/结果，槽 5 = 参数b
var s0 = 0
var s1 = 0
var s2 = 0
var ra = 0        ; 槽 3
var a  = 0        ; 槽 4
var b  = 0        ; 槽 5
var L  = 0
var g1 = 0
var g3 = 0
var g5 = 0
var ex = 0

L  = emit(lt, 4, 5)
g1 = emit(lt, 5, 4)
g3 = emit(sub, 5, 4)
     emit(jmp, 0, 0)
g5 = emit(sub, 4, 5)
     emit(jmp, 0, 0)
ex = emit(jmpi, 3, 0)

patch L,  5, g3
patch L,  6, g1
patch g1, 5, g5
patch g1, 6, ex
patch L+3, 3, L
patch L+5, 3, L

ra = cell(@after)
a = 48
b = 18
jump L

@after:
print a
