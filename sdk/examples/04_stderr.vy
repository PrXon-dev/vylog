; stdout 走数据，stderr 走诊断
var msg = u8[64]
var n = 0
var pad = 0

msg[0]=69 msg[1]=82 msg[2]=82 msg[3]=10
n = sys(14, msg, 4, pad)       ; stderr
print n                        ; stdout: 4
