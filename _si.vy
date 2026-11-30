var bits = bit[64]
var c = 0
var tgt = 0
bits[5] = 1
print bits[5]
tgt = cell(@skip)
jump tgt
c = 999
@skip:
print c
