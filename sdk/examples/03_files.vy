; 文件 I/O：写、追加、读回、删除
var fh = 0
var n  = 0
var rc = 0
var path = u8[64]
var data = u8[256]
var i = 0

; 拼文件名 "demo.txt"
i=0
path[i]=100 i=i+1 path[i]=101 i=i+1 path[i]=109 i=i+1 path[i]=111 i=i+1
path[i]=46  i=i+1 path[i]=116 i=i+1 path[i]=120 i=i+1 path[i]=116 i=i+1
path[i]=0   i=i+1

; ---- 第一次：覆写 "AAA" ----
data[0]=65 data[1]=65 data[2]=65
fh = sys(8, path, i, 1)
n  = sys(10, fh, data, 3)
print n                        ; 3
rc = sys(11, fh)

; ---- 第二次：追加 "BBB"（mode=2，不清空）----
data[0]=66 data[1]=66 data[2]=66
fh = sys(8, path, i, 2)
n  = sys(10, fh, data, 3)
print n                        ; 3
rc = sys(11, fh)

; ---- 读回，内容应该是 AAABBB ----
fh = sys(8, path, i, 0)
n  = sys(9, fh, data, 256)
print n                        ; 6
print data[0], data[3]         ; 65 66
rc = sys(11, fh)

; ---- 删掉 ----
rc = sys(15, path, 0, 0)
print rc                       ; 1
