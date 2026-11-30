var s0 = 0
var s1 = 0
var s2 = 0
var ra = 0
var a  = 0
var b  = 0
var tb = 0
var lb = 0
var eb = 0

lb  = emit(lt, 4, 5)
tb  = emit(lt, 5, 4)
eb  = emit(sub, 5, 4)
     emit(jmp, 0, 0)
     emit(jmp, 0, 0)
     emit(jmpi, 3, 0)

patch lb, 5, eb
patch lb, 6, tb
patch tb, 5, lb+4
patch tb, 6, lb+6
patch lb+3, 3, lb
patch lb+5, 3, lb

var md = 0
md = emit(mod, 4, 5)
     emit(jmpi, 3, 0)

ra = cell(@after1)
a = 1071
b = 462
jump lb
@after1:
print a
