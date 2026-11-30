var ra = 0
var a = 0
var b = 0
var L  = 0
var T  = 0
var E  = 0
L = emit(lt, 4, 5)
T = emit(lt, 5, 4)
ra = cell(@q)
jump L
@q:
print a
