; ---- 计算核：展开度 16 ----
; 24000000 工作量 / 16 项每组 => 1500000 轮
; 每轮 16 格 addi + 3 格开销 = 19 格 / 16 项 = 1.19 格每工作项
var n = 1500000
var i = 0
var s0 = 0
var s1 = 0
var s2 = 0
var s3 = 0
var s4 = 0
var s5 = 0
var s6 = 0
var s7 = 0
var s8 = 0
var s9 = 0
var s10 = 0
var s11 = 0
var s12 = 0
var s13 = 0
var s14 = 0
var s15 = 0
for i < n {
    s0 = s0 + 3
    s1 = s1 + 3
    s2 = s2 + 3
    s3 = s3 + 3
    s4 = s4 + 3
    s5 = s5 + 3
    s6 = s6 + 3
    s7 = s7 + 3
    s8 = s8 + 3
    s9 = s9 + 3
    s10 = s10 + 3
    s11 = s11 + 3
    s12 = s12 + 3
    s13 = s13 + 3
    s14 = s14 + 3
    s15 = s15 + 3
    i = i + 1
}
print s0 + s1 + s2 + s3 + s4 + s5 + s6 + s7 + s8 + s9 + s10 + s11 + s12 + s13 + s14 + s15
