var bits = bit[64]
var i = 0
bits[5] = 1
bits[9] = 1
print bits[5], bits[6], bits[9], bits[63]
if bits[5] == 1 { print 1 } else { print 0 }
bits[5] = 0
print bits[5], bits[9]
i = 5
bits[i] = 1
print bits[i]
