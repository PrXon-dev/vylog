; 多核版本（Vylog）：par for 按块切分同一个四路分派循环，结果写 o[]。
; tag 用 (i*2654435761)>>30 生成：两边算法完全一致，便于逐字对账。
var n = 1000000
var i = 0
var t = 0
var h = 0
var ty = u8[1048576]
var a = w[1048576]
var b = w[1048576]
var o = w[1048576]

while i < n {
  h = i*2654435761
  t = (h/1073741824) - ((h/1073741824)/4)*4
  ty[i] = t
  a[i] = i + 1
  b[i] = i + 2
  i = i + 1
}

i = 0
while i < n {
  t = ty[i]
  if t == 0 {
    o[i] = a[i]*b[i]
  } else {
    if t == 1 {
      o[i] = a[i] + b[i]
    } else {
      if t == 2 {
        o[i] = a[i] - b[i]
      } else {
        o[i] = a[i]
      }
    }
  }
  i = i + 1
}

var chk = 0
i = 0
while i < n {
  chk = chk + o[i]
  i = i + 4096
}
print chk
