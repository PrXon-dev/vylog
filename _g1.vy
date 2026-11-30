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
md = emit(mod, 4, 5)
print md
