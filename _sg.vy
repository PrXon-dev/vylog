var h = u8[8]
h[0] = 200
print h[0]
var bits = bit[64]
bits[5] = 1
print bits[5]
print bits[6]
c = 0
var tgt = 0
tgt = cell(@skip)
jump tgt
c = 999
@skip:
print c
