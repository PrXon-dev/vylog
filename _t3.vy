var ra   = 0
var acc  = 0
var ptr  = 0
var endp = 0
var cur  = 0
var sumH = 0
var arr = [17, 4, 91, 23, 8, 56]
var n   = 6

sumH = emit(ldi, 1, 0)
       emit(ldi, 4, 0)
       emit(jmp, 0, 0)
       emit(lt, 2, 3)
       emit(ldw, 4, 2)
       emit(add, 1, 4)
       emit(addi, 2, 1)
       emit(jmp, 0, 0)
       emit(jmpi, 0, 0)
patch sumH+2, 3, sumH+3
patch sumH+3, 5, sumH+4
patch sumH+3, 6, sumH+8
patch sumH+7, 3, sumH+3

ptr = arr
endp = arr + n
print ptr
print endp
ra = cell(@ok)
jump sumH
@ok:
print acc
