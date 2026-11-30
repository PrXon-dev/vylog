; web.vy -- a minimal HTTP/1.1 server, written in Vylog.
;
; No CRT, no libc, no framework. Eight syscall numbers are the
; entire contact surface with the OS; everything else is ordinary
; grid cells over u8[] buffers.

var ok = 0
var fd = 0
var c = 0
var n = 0
var tot = 0
var w = 0
var i = 0
var hlen = 0
var res = u8[512]
var req = u8[8192]

ok = sys(0, 0, 0, 0)        ; WSAStartup(2.2)
fd = sys(1, 2, 1, 6)        ; socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
ok = sys(2, fd, 8080, 0)    ; bind(fd, 8080)
ok = sys(3, fd, 64, 0)      ; listen(fd, 64)

; Build the response once. Per-request formatting would cost cells on
; every connection; the fixture only needs the bytes to be correct.
i = 0
res[i] = 72  i = i + 1
res[i] = 84  i = i + 1
res[i] = 84  i = i + 1
res[i] = 80  i = i + 1
res[i] = 47  i = i + 1
res[i] = 49  i = i + 1
res[i] = 46  i = i + 1
res[i] = 49  i = i + 1
res[i] = 32  i = i + 1
res[i] = 50  i = i + 1
res[i] = 48  i = i + 1
res[i] = 48  i = i + 1
res[i] = 32  i = i + 1
res[i] = 79  i = i + 1
res[i] = 75  i = i + 1
res[i] = 13  i = i + 1
res[i] = 10  i = i + 1
res[i] = 67  i = i + 1
res[i] = 111  i = i + 1
res[i] = 110  i = i + 1
res[i] = 116  i = i + 1
res[i] = 101  i = i + 1
res[i] = 110  i = i + 1
res[i] = 116  i = i + 1
res[i] = 45  i = i + 1
res[i] = 76  i = i + 1
res[i] = 101  i = i + 1
res[i] = 110  i = i + 1
res[i] = 103  i = i + 1
res[i] = 116  i = i + 1
res[i] = 104  i = i + 1
res[i] = 58  i = i + 1
res[i] = 32  i = i + 1
res[i] = 50  i = i + 1
res[i] = 13  i = i + 1
res[i] = 10  i = i + 1
res[i] = 67  i = i + 1
res[i] = 111  i = i + 1
res[i] = 110  i = i + 1
res[i] = 110  i = i + 1
res[i] = 101  i = i + 1
res[i] = 99  i = i + 1
res[i] = 116  i = i + 1
res[i] = 105  i = i + 1
res[i] = 111  i = i + 1
res[i] = 110  i = i + 1
res[i] = 58  i = i + 1
res[i] = 32  i = i + 1
res[i] = 99  i = i + 1
res[i] = 108  i = i + 1
res[i] = 111  i = i + 1
res[i] = 115  i = i + 1
res[i] = 101  i = i + 1
res[i] = 13  i = i + 1
res[i] = 10  i = i + 1
res[i] = 13  i = i + 1
res[i] = 10  i = i + 1
res[i] = 104  i = i + 1
res[i] = 105  i = i + 1
hlen = i

tot = 0
w = 0
while w < 20000 {
  c = sys(4, fd, 0, 0)                ; accept
  if c > 0 {
    n = sys(5, c, req, 8192)          ; recv(c, req, 8192)
    tot = tot + n
    ok = sys(6, c, res, hlen)         ; send(c, res, hlen)
    ok = sys(7, c, 0, 0)              ; closesocket(c)
  }
  w = w + 1
}
print tot
