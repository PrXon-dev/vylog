; ---- 计算核心对照组：编译器生成，14 条链 ----
; 与 gen14.vy 同工作量（14 项 × 1000000 轮），但由编译器走普通变量路径生成。
; 用来量「用户自己塞表」相对「编译器给的最优」差多少。
var n = 1000000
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
    i = i + 1
}
print s0 + s1 + s2 + s3 + s4 + s5 + s6 + s7 + s8
