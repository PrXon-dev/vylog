; web_ka.vy -- keep-alive HTTP/1.1 server.
;
; The accept/close cost is the whole story in the one-shot server:
; every request pays a TCP handshake and teardown. This version holds
; the connection and serves requests until the peer closes, so the
; measured QPS is the grid's own throughput.
var ok = 0
var fd = 0
var c = 0
var n = 0
var tot = 0
var w = 0
var i = 0
var hlen = 0
var live = 0
var res = u8[512]
var req = u8[8192]

ok = sys(0, 0, 0, 0)
fd = sys(1, 2, 1, 6)
ok = sys(2, fd, 8082, 0)
ok = sys(3, fd, 128, 0)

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
res[i] = 107  i = i + 1
res[i] = 101  i = i + 1
res[i] = 101  i = i + 1
res[i] = 112  i = i + 1
res[i] = 45  i = i + 1
res[i] = 97  i = i + 1
res[i] = 108  i = i + 1
res[i] = 105  i = i + 1
res[i] = 118  i = i + 1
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
while w < 4096 {
  c = sys(4, fd, 0, 0)
  if c > 0 {
    live = 1
    while live > 0 {
      n = sys(5, c, req, 8192)
      if n > 0 {
        ok = sys(6, c, res, hlen)
        tot = tot + 1
      }
      if n < 1 { live = 0 }
    }
    ok = sys(7, c, 0, 0)
  }
  w = w + 1
}
print tot
