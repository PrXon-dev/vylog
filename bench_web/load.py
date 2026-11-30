"""Keep-alive load generator: one connection, N sequential requests."""
import socket, sys, time
PORT=int(sys.argv[1]); N=int(sys.argv[2])
s=socket.create_connection(('127.0.0.1',PORT),timeout=10)
buf=b''
ok=0
t0=time.perf_counter()
for _ in range(N):
    s.sendall(b'GET / HTTP/1.1\r\nHost: x\r\n\r\n')
    while b'\r\n\r\nhi' not in buf:
        b=s.recv(4096)
        if not b: raise SystemExit('closed at %d'%ok)
        buf+=b
    buf=buf[buf.find(b'\r\n\r\nhi')+6:]
    ok+=1
el=time.perf_counter()-t0
s.close()
print(f"n={ok} time={el*1000:.0f}ms qps={ok/el:.0f}")
