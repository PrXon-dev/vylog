var s0 = 0
var s1 = 0
var s2 = 0
var ra = 0        ; 槽 3：返回格号
var a  = 0        ; 槽 4：参数 a / 返回值
var b  = 0        ; 槽 5：参数 b
var tb  = 0
var lb  = 0
var eb  = 0
lb  = emit(lt, 4, 5)      ; +0: a<b ?  -> 真跳 g3，假跳 g1
tb  = emit(lt, 5, 4)      ; +1: b<a ?
eb  = emit(sub, 5, 4)     ; +2: b -= a
     emit(jmp, 0, 0)     ; +3: 回 lb
     emit(jmp, 0, 0)     ; +5: 回 lb
     emit(jmpi, 3, 0)    ; +6: 返回到槽 3
patch lb, 5, eb            ; a<b 为真 -> b -= a
patch lb, 6, tb            ; 为假 -> 试 b<a
patch tb, 5, lb+4          ; b<a 为真 -> a -= b
patch tb, 6, lb+6          ; 都为假 -> 相等，返回
patch lb+3, 3, lb
patch lb+5, 3, lb
md = emit(mod, 4, 5)     ; +0: a = a % b
     emit(jmpi, 3, 0)    ; +1: 返回
ra = cell(@after1)
a = 1071
b = 462
jump lb
@after1:
print a                  ; 21
ra = cell(@after2)
a = 48
b = 18
jump lb
@after2:
print a                  ; 6
ra = cell(@after3)
a = 7
b = 3
jump md
@after3:
print a                  ; 1
