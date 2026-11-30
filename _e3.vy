var ra = 0
var a = 7
var b = 3
var lb = 0
var md = 0
lb = emit(lt, 4, 5)
md = emit(mod, 4, 5)
ra = cell(@q)
jump md
@q:
print a
