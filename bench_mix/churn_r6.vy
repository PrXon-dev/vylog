; churn.vy 的寄存器纪律版：把热循环用到的四个变量排进前 6 个槽，
; 让 wave 这个「每 200k 次才碰一次」的冷变量退回内存。
; 算法与 churn.vy 逐字一致，只改声明顺序。
var n = 200000
var freehead = 0 - 1
var live = 0 - 1
var cnt = 0
var x = 0
var acc = 0
var wave = 0
var i = 0
var nxt = w[262144]
var val = w[262144]

while i < n {
  val[i] = i
  nxt[i] = freehead
  freehead = i
  i = i + 1
}

wave = 0
while wave < 8 {
  live = 0 - 1
  cnt = 0
  while cnt < n {
    x = freehead
    val[x] = val[x]*3 + wave
    freehead = nxt[x]
    nxt[x] = live
    live = x
    cnt = cnt + 1
  }
  while live != (0 - 1) {
    x = live
    acc = acc + val[x]
    live = nxt[x]
    nxt[x] = freehead
    freehead = x
  }
  wave = wave + 1
}
print acc
