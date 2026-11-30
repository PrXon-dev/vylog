; u8 / 位图 / 64 位数组的「带基址」读改写。
;
; 寄存器按出现频次分配，所以第一个数组的 base 常常是 0——这时
; (base<<32|下标槽) 恰好等于槽号，缺陷不暴露。第二个数组起 base
; 非零，打包值远超槽数，就会踩到 DCE 的下标读检查：装下标的
; ldi 被当死代码删掉，地址沿用上一个残留值（实测 age[1] 写成 45）。
;
; 必须带循环：没有回边时 JIT 直接拒绝，缺陷同样不暴露。
var first  = u8[64]
var second = u8[64]
var flags  = bit[256]
var w      = [0,0,0,0,0,0,0,0]

first[3]  = 11
second[1] = 45
second[3] = 7
w[2] = 5
w[5] = 9

var warm = 0
var i = 0
while i < 8 {
  warm = warm + i
  i = i + 1
}

second[1] = second[1] + 1
second[3] = second[3] * 3
w[2] = w[2] + 7
w[5] = w[5] + w[2]
flags[9] = 1
flags[130] = 1

print first[3], second[1], second[3]
print flags[9], flags[130], flags[8]
print w[2], w[5], warm
